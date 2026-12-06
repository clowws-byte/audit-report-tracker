# Audit Report and AWP Tracker - uploader for the office PC (Windows PowerShell 5.1+, nothing to install).
#
# Scans the Z: drive folders below for files saved on or after 1 Nov 2026, keeps the latest version,
# and sends new or updated ones to the tracker through the "ingest" function.
# Reads INGEST_URL and INGEST_TOKEN from settings.txt in the same folder.
# Writes a log to sync_log.txt in the same folder.

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile = Join-Path $here 'sync_log.txt'

function Log([string]$msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8
}

# ---------------------------------------------------------------- settings
$settings = @{}
$settingsFile = Join-Path $here 'settings.txt'
if (-not (Test-Path -LiteralPath $settingsFile)) { Log "settings.txt not found in $here"; exit 1 }
foreach ($line in Get-Content -LiteralPath $settingsFile) {
    if ($line -match '^\s*([A-Z_]+)\s*=\s*(.+?)\s*$') { $settings[$Matches[1]] = $Matches[2] }
}
$url = $settings['INGEST_URL']; $token = $settings['INGEST_TOKEN']
if (-not $url -or -not $token) { Log 'INGEST_URL or INGEST_TOKEN missing in settings.txt'; exit 1 }

$sources = @(
    @{ type = 'report'; root = 'Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)'; ext = @('.pdf') },
    @{ type = 'awp';    root = 'Z:\HQ\SharingFromAudit\HQ\3.0 Tax Dept (AWP)';  ext = @('.pdf', '.xlsx', '.xlsm', '.xls', '.docx', '.doc', '.zip') },
    @{ type = 'awp';    root = 'Z:\HQ\SharingFromAudit\Seremban';               ext = @('.pdf', '.xlsx', '.xlsm', '.xls', '.docx', '.doc', '.zip') }
)
$cutoffUtc = [DateTimeOffset]::Parse('2026-11-01T00:00:00+08:00').UtcDateTime

# ---------------------------------------------------------------- helpers
function Norm([string]$s) { return (($s.ToUpper() -replace '[^A-Z0-9]', '') -replace 'SDNBHD', '') }
function Slug([string]$s, [int]$n) { $x = $s -replace '[^A-Za-z0-9]', ''; if ($x.Length -gt $n) { $x = $x.Substring(0, $n) }; return $x }

function Parse-Name([string]$stem) {
    $fye = $null
    $m = [regex]::Match($stem, '(\d{1,2})\.(\d{1,2})\.(\d{4})')
    if ($m.Success) { $fye = '{0}-{1:D2}-{2:D2}' -f $m.Groups[3].Value, [int]$m.Groups[2].Value, [int]$m.Groups[1].Value }
    $company = ([regex]::Split($stem, '\s*-?\s*(?:FYE\s*)?\d{1,2}\.\d{1,2}\.\d{4}')[0]).Trim(' ', '-').ToUpper()
    if (-not $company) { $company = $stem.ToUpper() }
    return @{ company = $company; fye = $fye }
}

function Sha1Hex8([string]$s) {
    $sha = [Security.Cryptography.SHA1]::Create()
    $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s))
    return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 8)
}

function Make-Id($type, $company, $fye, $stem) {
    $f = if ($fye) { $fye -replace '-', '' } else { 'nodate' }
    if ($type -eq 'report') { return 'r_' + (Slug $company 40) + '_' + $f }
    return 'a_' + (Slug $company 30) + '_' + $f + '_' + (Sha1Hex8 (Norm $stem))
}

function Similar([string]$a, [string]$b) {
    # Levenshtein ratio; 0.9 or more counts as the same file saved twice with a slightly different name
    if ($a -eq $b) { return $true }
    $max = [Math]::Max($a.Length, $b.Length)
    if ($max -eq 0) { return $true }
    if ([Math]::Abs($a.Length - $b.Length) / $max -gt 0.1) { return $false }
    $prev = New-Object int[] ($b.Length + 1); $cur = New-Object int[] ($b.Length + 1)
    for ($j = 0; $j -le $b.Length; $j++) { $prev[$j] = $j }
    for ($i = 1; $i -le $a.Length; $i++) {
        $cur[0] = $i
        for ($j = 1; $j -le $b.Length; $j++) {
            $cost = if ($a[$i - 1] -eq $b[$j - 1]) { 0 } else { 1 }
            $cur[$j] = [Math]::Min([Math]::Min($prev[$j] + 1, $cur[$j - 1] + 1), $prev[$j - 1] + $cost)
        }
        $tmp = $prev; $prev = $cur; $cur = $tmp
    }
    return (1 - $prev[$b.Length] / $max) -ge 0.9
}

# ---------------------------------------------------------------- scan
Log '--- sync started'
$files = New-Object System.Collections.Generic.List[object]
foreach ($src in $sources) {
    if (-not (Test-Path -LiteralPath $src.root)) { Log "WARNING: folder not found, skipped: $($src.root)"; continue }
    Get-ChildItem -LiteralPath $src.root -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
        $ext = $_.Extension.ToLower()
        if ($src.ext -notcontains $ext -or $_.Name.StartsWith('~$') -or $_.LastWriteTimeUtc -lt $cutoffUtc) { return }
        $rel = $_.FullName.Substring($src.root.Length).TrimStart('\') -replace '\\', '/'
        $stem = [IO.Path]::GetFileNameWithoutExtension($_.Name)
        $p = Parse-Name $stem
        $top = ($rel -split '/')[0]
        $fy = [regex]::Match($top, '(20\d{2})')
        $fyFolder = if ($fy.Success -and ($rel -match '/')) { $fy.Groups[1].Value } elseif ($p.fye) { $p.fye.Substring(0, 4) } else { '' }
        $key = if ($src.type -eq 'report') { Norm $p.company } else { Norm $stem }
        $files.Add([pscustomobject]@{
            type = $src.type; root = $src.root; path = $_.FullName; rel = $rel; name = $_.Name; stem = $stem; ext = $ext
            mtime = $_.LastWriteTimeUtc; company = $p.company; fye = $p.fye; fy_folder = $fyFolder; key = $key; size = $_.Length
        })
    }
}

# latest version only
$groups = New-Object System.Collections.Generic.List[object]
foreach ($f in ($files | Sort-Object mtime -Descending)) {
    $found = $false
    foreach ($g in $groups) {
        if ($g.type -eq $f.type -and $g.fye -eq $f.fye -and (Similar $g.key $f.key)) { $found = $true; break }
    }
    if (-not $found) { $groups.Add($f) }
}
$nr = @($groups | Where-Object { $_.type -eq 'report' }).Count
Log ("Found {0} audit reports and {1} AWPs saved since 1 Nov 2026 (latest version each)." -f $nr, ($groups.Count - $nr))

# ---------------------------------------------------------------- compare and upload
$hdr = @{ 'x-ingest-token' = $token }
$state = @{}
foreach ($r in (Invoke-RestMethod -Method Post -Uri ($url + '?action=state') -Headers $hdr -TimeoutSec 120)) { $state[$r.id] = $r }

$added = 0; $replaced = 0; $same = 0; $handled = 0; $failed = 0
foreach ($f in $groups) {
    $id = Make-Id $f.type $f.company $f.fye $f.stem
    $cur = $state[$id]
    if ($cur -and $cur.status -ne 'pending') { $handled++; continue }
    if ($cur -and $cur.has_file -and $cur.saved_at) {
        $savedUtc = [DateTimeOffset]::Parse($cur.saved_at).UtcDateTime
        if ($savedUtc.AddSeconds(1) -ge $f.mtime) { $same++; continue }
    }
    if ($f.size -gt 50MB) { Log "SKIPPED (over 50 MB): $($f.rel)"; $failed++; continue }
    $meta = [ordered]@{
        id = $id; doc_type = $f.type; company = $f.company; fye = $f.fye; fy_folder = $f.fy_folder
        saved_at = $f.mtime.ToString('yyyy-MM-ddTHH:mm:ssZ'); file_name = $f.name; source_path = $f.rel
        source_root = $f.root; ext = $f.ext
    }
    $metaB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($meta | ConvertTo-Json -Compress)))
    try {
        $bytes = [IO.File]::ReadAllBytes($f.path)
        $res = Invoke-RestMethod -Method Post -Uri ($url + '?action=upload') -Headers @{ 'x-ingest-token' = $token; 'x-meta' = $metaB64 } `
            -Body $bytes -ContentType 'application/octet-stream' -TimeoutSec 600
        if ($res.skipped) { $handled++ }
        elseif ($cur -and -not $cur.has_file) { $added++; Log "attached $($f.type): $($f.company)  FYE $($f.fye)  ($($f.rel))" }
        elseif ($cur) { $replaced++; Log "updated $($f.type): $($f.company)  FYE $($f.fye)  ($($f.rel))" }
        else { $added++; Log "added $($f.type): $($f.company)  FYE $($f.fye)  ($($f.rel))" }
    } catch {
        $failed++; Log "FAILED: $($f.rel)  $($_.Exception.Message)"
    }
}
Log ("Done. Added/attached {0}, updated {1}, unchanged {2}, already handled {3}, failed {4}." -f $added, $replaced, $same, $handled, $failed)
