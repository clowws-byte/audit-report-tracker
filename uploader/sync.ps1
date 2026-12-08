# Audit Report and AWP Tracker - uploader for the office PC (Windows PowerShell 5.1+, nothing to install).
#
# Audit reports: one row per company + FYE, the latest PDF saved on or after 1 Nov 2026.
# Audit AWPs:    one row per client folder (company + FYE taken from the folder name, e.g.
#                "X Nine Sdn Bhd 30.06.2026" or "Mygam Interactive Sdn Bhd- 30 June 2026"), uploaded as
#                one ZIP of the whole client folder. Only client folders dated 1 Nov 2026 or later (one row per client + FYE).
# Reads INGEST_URL and INGEST_TOKEN from settings.txt in the same folder; writes sync_log.txt there.

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$logFile = Join-Path $here 'sync_log.txt'
$mutex = New-Object System.Threading.Mutex($false, 'Local\AuditTrackerSync')
if (-not $mutex.WaitOne(0)) { exit 0 }   # another sync is still running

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
    @{ type = 'report'; root = 'Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)' },
    @{ type = 'awp';    root = 'Z:\HQ\SharingFromAudit\HQ\3.0 Tax Dept (AWP)' },
    @{ type = 'awp';    root = 'Z:\HQ\SharingFromAudit\Seremban' }
)
$skipNames = @('thumbs.db', 'desktop.ini', '.ds_store')
$cutoffUtc = [DateTimeOffset]::Parse('2026-11-01T00:00:00+08:00').UtcDateTime
$zipLimit = 1900MB
$tmpDir = Join-Path $env:TEMP 'AuditTrackerSync'
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null

# ---------------------------------------------------------------- helpers
function Norm([string]$s) { return (($s.ToUpper() -replace '[^A-Z0-9]', '') -replace 'SDNBHD', '') }
function Slug([string]$s, [int]$n) { $x = $s -replace '[^A-Za-z0-9]', ''; if ($x.Length -gt $n) { $x = $x.Substring(0, $n) }; return $x }

$months = @{ JAN = 1; FEB = 2; MAR = 3; APR = 4; MAY = 5; JUN = 6; JUL = 7; AUG = 8; SEP = 9; OCT = 10; NOV = 11; DEC = 12 }
$reNum = '(?<!\d)(\d{1,2})\s*[./-]\s*(\d{1,2})\s*[./-]\s*(20\d{2})(?!\d)'
$reMon = '(?i)(?<!\d)(\d{1,2})(?:st|nd|rd|th)?[\s.-]*(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|June?|July?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)[\s.,-]*(20\d{2})(?!\d)'
$reSuffix = '(?i)\b(SDN\.?\s*BHD\.?|BHD\.?|BERHAD|PLT|LLP|ENTERPRISES?|LTD\.?|LIMITED|TRADING|PERTUBUHAN|KOPERASI|PERSATUAN)(?![A-Za-z])'
$reGeneric = '(?i)^(archive|archieve|achieve|archived|draft|report|signed|backup|done|completed|old|ma|management|last year|cy|py)\b'

# Finds a date such as 30.06.2026, 30/6/2026 or 30 June 2026. Returns @{ fye = 'yyyy-MM-dd'; rest = text without it }
function Find-Date([string]$s) {
    foreach ($re in @($reNum, $reMon)) {
        $m = [regex]::Match($s, $re)
        if (-not $m.Success) { continue }
        $d = [int]$m.Groups[1].Value; $y = [int]$m.Groups[3].Value
        $mo = if ($re -eq $reNum) { [int]$m.Groups[2].Value } else { $months[$m.Groups[2].Value.Substring(0, 3).ToUpper()] }
        if ($mo -lt 1 -or $mo -gt 12 -or $d -lt 1 -or $d -gt 31) { continue }
        return @{ fye = ('{0}-{1:D2}-{2:D2}' -f $y, $mo, $d); rest = $s.Remove($m.Index, $m.Length) }
    }
    return @{ fye = $null; rest = $s }
}

function Clean-Company([string]$s) {
    $s = $s -replace '(?i)\bFYE\b', ' ' -replace '\s+', ' '
    $s = $s.Trim(' ', '-', '_', ',', '.', '(', [char]0x2013)
    if ($s.EndsWith('(')) { $s = $s.TrimEnd('(').Trim() }
    return $s.ToUpper()
}

# Is this folder name a client folder? ("X Nine Sdn Bhd 30.06.2026" yes, "95. 02.12.2026" / "Draft report & AWP" no)
function Client-Info([string]$seg) {
    $d = Find-Date $seg
    $rest = ($d.rest -replace '^\s*\d+\s*[.)]\s*', '')
    $letters = ($rest -replace '[^A-Za-z]', '')
    if ($rest -match $reGeneric) { return $null }
    if ($rest -match $reSuffix -or ($d.fye -and $letters.Length -ge 3)) {
        return @{ company = (Clean-Company $rest); fye = $d.fye }
    }
    return $null
}

function Parse-Name([string]$stem) {
    $fye = $null
    $m = [regex]::Match($stem, '(\d{1,2})\.(\d{1,2})\.(\d{4})')
    if ($m.Success) { $fye = '{0}-{1:D2}-{2:D2}' -f $m.Groups[3].Value, [int]$m.Groups[2].Value, [int]$m.Groups[1].Value }
    $company = ([regex]::Split($stem, '\s*-?\s*(?:FYE\s*)?\d{1,2}\.\d{1,2}\.\d{4}')[0]).Trim(' ', '-').ToUpper()
    if (-not $company) { $company = $stem.ToUpper() }
    return @{ company = $company; fye = $fye }
}

function Make-Id($type, $company, $fye) {
    $f = if ($fye) { $fye -replace '-', '' } else { 'nodate' }
    if ($type -eq 'report') { return 'r_' + (Slug $company 40) + '_' + $f }
    return 'a_' + (Slug $company 40) + '_' + $f
}

function Similar([string]$a, [string]$b) {
    # Levenshtein ratio; 0.9 or more counts as the same name typed slightly differently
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

# Fast recursive file listing. Folders with very long paths fall back to Get-ChildItem.
function Get-AllFiles([string]$root) {
    $out = New-Object System.Collections.Generic.List[IO.FileInfo]
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            $di = New-Object IO.DirectoryInfo($dir)
            $here1 = New-Object System.Collections.Generic.List[IO.FileInfo]
            $subs = New-Object System.Collections.Generic.List[string]
            foreach ($f in $di.EnumerateFiles()) { $here1.Add($f) }
            foreach ($sub in $di.EnumerateDirectories()) {
                if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) { $subs.Add($sub.FullName) }
            }
            $out.AddRange($here1); foreach ($s in $subs) { $stack.Push($s) }
        } catch [IO.PathTooLongException] {
            Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object { $out.Add($_) }
        } catch { }
    }
    return , $out
}

# Opens a file for reading even while Excel has it open; very long paths are copied out with robocopy first.
function Open-Read([string]$path) {
    try { return New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete') }
    catch {
        $dst = Join-Path $tmpDir 'long'
        New-Item -ItemType Directory -Force -Path $dst | Out-Null
        $name = [IO.Path]::GetFileName($path); $src = $path.Substring(0, $path.Length - $name.Length - 1)
        & robocopy.exe $src $dst $name /R:1 /W:1 /NJH /NJS /NFL /NDL /NP | Out-Null
        $copy = Join-Path $dst $name
        if (-not (Test-Path -LiteralPath $copy)) { throw }
        return New-Object IO.FileStream($copy, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 65536, [IO.FileOptions]::DeleteOnClose)
    }
}

# ZIP of a client folder. $recentOnly = only files saved since 1 Nov 2026. Returns number of files inside.
function Build-Zip($files, [string]$dir, [string]$top, [string]$zipPath, [bool]$recentOnly) {
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    $fs = [IO.File]::Open($zipPath, [IO.FileMode]::CreateNew)
    $zip = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
    $n = 0
    try {
        foreach ($f in $files) {
            if ($f.Name.StartsWith('~$') -or $skipNames -contains $f.Name.ToLower() -or $f.Extension -in @('.tmp', '.lnk')) { continue }
            if ($recentOnly -and $f.LastWriteTimeUtc -lt $cutoffUtc) { continue }
            $inner = $top + '/' + ($f.FullName.Substring($dir.Length).TrimStart('\') -replace '\\', '/')
            try {
                $in = Open-Read $f.FullName
                try {
                    $e = $zip.CreateEntry($inner, [IO.Compression.CompressionLevel]::Optimal)
                    $e.LastWriteTime = [DateTimeOffset]$f.LastWriteTime
                    $out = $e.Open(); try { $in.CopyTo($out) } finally { $out.Dispose() }
                    $n++
                } finally { $in.Dispose() }
            } catch { Log "  could not read, left out of ZIP: $inner" }
        }
    } finally { $zip.Dispose(); $fs.Dispose() }
    return $n
}

# Uploads a file in three steps: ask for a one-time upload link, PUT the file straight into storage, then
# record the row. This has no 50 MB limit (the bucket allows up to 2 GB).
function Send-File($meta, [string]$filePath, [string]$contentType) {
    $metaB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($meta | ConvertTo-Json -Compress)))
    $h = @{ 'x-ingest-token' = $token; 'x-meta' = $metaB64 }
    $link = Invoke-RestMethod -Method Post -Uri ($url + '?action=upload_url') -Headers $h -TimeoutSec 120
    if ($link.skipped) { return $link }
    Invoke-WebRequest -Method Put -Uri $link.signedUrl -InFile $filePath -ContentType $contentType -Headers @{ 'x-upsert' = 'true' } `
        -UseBasicParsing -TimeoutSec 3600 | Out-Null
    return Invoke-RestMethod -Method Post -Uri ($url + '?action=commit') -Headers $h -TimeoutSec 120
}

function To-Utc($v) {
    if ($v -is [datetime]) { return $v.ToUniversalTime() }
    return [DateTimeOffset]::Parse([string]$v, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime
}

# Client folders under an AWP root: walks folders only (not files) and stops at the first folder whose
# name looks like a client, e.g. "X Nine Sdn Bhd 30.06.2026".
function Find-ClientFolders([string]$root) {
    $out = New-Object System.Collections.Generic.List[object]
    $stack = New-Object System.Collections.Generic.Stack[object]
    $stack.Push(@($root, '', 0))
    while ($stack.Count -gt 0) {
        $e = $stack.Pop(); $dir = $e[0]; $rel = $e[1]; $depth = $e[2]
        try { $subs = (New-Object IO.DirectoryInfo($dir)).GetDirectories() } catch { continue }
        foreach ($sub in $subs) {
            if (($sub.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
            $r = if ($rel) { $rel + '/' + $sub.Name } else { $sub.Name }
            $info = Client-Info $sub.Name
            if ($info) {
                $d = if ($sub.CreationTimeUtc -gt $sub.LastWriteTimeUtc) { $sub.CreationTimeUtc } else { $sub.LastWriteTimeUtc }
                $out.Add([pscustomobject]@{ path = $sub.FullName; crel = $r; top = $sub.Name; company = $info.company; fye = $info.fye; mtime = $d })
            } elseif ($depth -lt 6) { $stack.Push(@($sub.FullName, $r, ($depth + 1))) }
        }
    }
    return , $out
}

# Waits at most 2 minutes for the Z: drive to answer (a disconnected network drive can hang forever).
function Test-Folder([string]$p) {
    $j = Start-Job -ScriptBlock { param($x) Test-Path -LiteralPath $x } -ArgumentList $p
    $ok = $false
    if (Wait-Job $j -Timeout 120) { $ok = [bool](Receive-Job $j) } else { Log "WARNING: no answer from $p after 2 minutes (is the Z: drive connected?)" }
    Remove-Job $j -Force
    return $ok
}

# ---------------------------------------------------------------- scan
Log '--- sync started'
try {
$reports = New-Object System.Collections.Generic.List[object]
$clients = New-Object System.Collections.Generic.List[object]
foreach ($src in $sources) {
    if (-not (Test-Folder $src.root)) { Log "WARNING: folder not found, skipped: $($src.root)"; continue }
    Log "Scanning $($src.root) ..."
    $t0 = Get-Date
    if ($src.type -eq 'report') {
        $all = Get-AllFiles $src.root
        foreach ($fi in $all) {
            if ($fi.LastWriteTimeUtc -lt $cutoffUtc -or $fi.Name.StartsWith('~$') -or $fi.Extension.ToLower() -ne '.pdf') { continue }
            $rel = $fi.FullName.Substring($src.root.Length).TrimStart('\') -replace '\\', '/'
            $p = Parse-Name ([IO.Path]::GetFileNameWithoutExtension($fi.Name))
            $top = ($rel -split '/')[0]
            $fy = [regex]::Match($top, '(20\d{2})')
            $fyFolder = if ($fy.Success -and ($rel -match '/')) { $fy.Groups[1].Value } elseif ($p.fye) { $p.fye.Substring(0, 4) } else { '' }
            $reports.Add([pscustomobject]@{ path = $fi.FullName; rel = $rel; name = $fi.Name; mtime = $fi.LastWriteTimeUtc
                company = $p.company; fye = $p.fye; fy_folder = $fyFolder; key = (Norm $p.company); size = $fi.Length; root = $src.root })
        }
        Log ("  {0:N0} files checked in {1:N0} s, {2} saved since 1 Nov 2026" -f $all.Count, ((Get-Date) - $t0).TotalSeconds, $reports.Count)
        $all = $null
    } else {
        $found = Find-ClientFolders $src.root
        $n = 0
        foreach ($c in $found) {
            if ($c.mtime -lt $cutoffUtc) { continue }
            $c | Add-Member root $src.root
            $clients.Add($c); $n++
        }
        Log ("  {0} client folders found in {1:N0} s, {2} dated 1 Nov 2026 or later" -f $found.Count, ((Get-Date) - $t0).TotalSeconds, $n)
    }
}

# reports: latest version per company + FYE
$items = New-Object System.Collections.Generic.List[object]
foreach ($f in ($reports | Sort-Object mtime -Descending)) {
    $dup = $false
    foreach ($g in $items) { if ($g.fye -eq $f.fye -and (Similar $g.key $f.key)) { $dup = $true; break } }
    if (-not $dup) { $f | Add-Member type 'report'; $items.Add($f) }
}
$nr = $items.Count

# AWPs: one row per client folder. FYE from the folder name, otherwise the most common date in its file names.
foreach ($c in $clients) {
    $c | Add-Member files (Get-AllFiles $c.path)
    if (-not $c.fye) {
        $cnt = @{}
        foreach ($fi in $c.files) { $d = (Find-Date ([IO.Path]::GetFileNameWithoutExtension($fi.Name))).fye; if ($d) { $cnt[$d] = 1 + [int]$cnt[$d] } }
        if ($cnt.Count) { $c.fye = ($cnt.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key }
    }
}
# same client + FYE in two places (e.g. moved to Archive): keep the newest folder
$awps = New-Object System.Collections.Generic.List[object]
foreach ($g in ($clients | Sort-Object mtime -Descending)) {
    $key = Norm $g.company
    $dup = $false
    foreach ($h in $awps) { if ($h.fye -eq $g.fye -and (Similar $h.key $key)) { $dup = $true; break } }
    if (-not $dup) { $g | Add-Member key $key; $g | Add-Member type 'awp'; $awps.Add($g) }
}
Log ("Found {0} audit reports and {1} AWP client folders dated 1 Nov 2026 or later." -f $nr, $awps.Count)

# ---------------------------------------------------------------- compare and upload
$state = @{}
foreach ($r in (Invoke-RestMethod -Method Post -Uri ($url + '?action=state') -Headers @{ 'x-ingest-token' = $token } -TimeoutSec 120)) { $state[$r.id] = $r }

$added = 0; $replaced = 0; $same = 0; $handled = 0; $failed = 0
$todo = New-Object System.Collections.Generic.List[object]
foreach ($x in $items) { $todo.Add($x) }
foreach ($x in $awps) { $todo.Add($x) }
foreach ($f in $todo) {
    $id = Make-Id $f.type $f.company $f.fye
    $cur = $state[$id]
    if ($cur -and $cur.status -ne 'pending') { $handled++; continue }
    if ($cur -and $cur.has_file -and $cur.saved_at -and (To-Utc $cur.saved_at).AddSeconds(1) -ge $f.mtime) { $same++; continue }
    $label = if ($f.type -eq 'awp') { $f.crel } else { $f.rel }
    try {
        if ($f.type -eq 'report') {
            if ($f.size -gt $zipLimit) { Log "SKIPPED (over 1.9 GB): $label"; $failed++; continue }
            $upPath = Join-Path $tmpDir ($id + '.pdf')
            $in = Open-Read $f.path
            try { $o = [IO.File]::Create($upPath); try { $in.CopyTo($o) } finally { $o.Dispose() } } finally { $in.Dispose() }
            $ctype = 'application/pdf'
            $meta = [ordered]@{ id = $id; doc_type = 'report'; company = $f.company; fye = $f.fye; fy_folder = $f.fy_folder
                saved_at = $f.mtime.ToString('yyyy-MM-ddTHH:mm:ssZ'); file_name = $f.name; source_path = $f.rel; source_root = $f.root; ext = '.pdf' }
        } else {
            $upPath = Join-Path $tmpDir ($id + '.zip')
            $n = Build-Zip $f.files $f.path $f.top $upPath $false     # the whole client folder
            $note = ''
            if ((Get-Item -LiteralPath $upPath).Length -gt $zipLimit) {
                $n = Build-Zip $f.files $f.path $f.top $upPath $true
                $note = ' (whole folder is over 1.9 GB, so only files saved since 1 Nov 2026 are in the ZIP)'
            }
            if ((Get-Item -LiteralPath $upPath).Length -gt $zipLimit) { Log "SKIPPED (ZIP over 1.9 GB): $label"; $failed++; Remove-Item -LiteralPath $upPath -Force; continue }
            if ($n -eq 0) { Log "SKIPPED (no readable files): $label"; $failed++; Remove-Item -LiteralPath $upPath -Force; continue }
            $mb = [Math]::Round((Get-Item -LiteralPath $upPath).Length / 1MB, 1)
            $ctype = 'application/zip'
            $fileName = (($f.top -replace '[\\/:*?"<>|]', '_').Trim()) + '.zip'
            $meta = [ordered]@{ id = $id; doc_type = 'awp'; company = $f.company; fye = $f.fye; fy_folder = $(if ($f.fye) { $f.fye.Substring(0, 4) } else { '' })
                saved_at = $f.mtime.ToString('yyyy-MM-ddTHH:mm:ssZ'); file_name = $fileName; source_path = $f.crel; source_root = $f.root; ext = '.zip' }
            $label = "$label  [$n files, $mb MB]$note"
        }
        try { $res = Send-File $meta $upPath $ctype } finally { if (Test-Path -LiteralPath $upPath) { Remove-Item -LiteralPath $upPath -Force } }
        if ($res.skipped) { $handled++ }
        elseif ($cur -and -not $cur.has_file) { $added++; Log "attached $($f.type): $($f.company)  FYE $($f.fye)  ($label)" }
        elseif ($cur) { $replaced++; Log "updated $($f.type): $($f.company)  FYE $($f.fye)  ($label)" }
        else { $added++; Log "added $($f.type): $($f.company)  FYE $($f.fye)  ($label)" }
    } catch {
        $failed++; Log "FAILED: $label  $($_.Exception.Message)"
    }
}
Log ("Done. Added/attached {0}, updated {1}, unchanged {2}, already handled {3}, failed {4}." -f $added, $replaced, $same, $handled, $failed)
} catch {
    Log ("ERROR: " + $_.Exception.Message + " (line " + $_.InvocationInfo.ScriptLineNumber + ")")
    exit 1
}
