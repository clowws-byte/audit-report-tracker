"""
Sync final audit reports and audit AWPs from the Z: drive into the Audit Report Tracker (Supabase).

What it does
  * Scans the "7. FINAL AUDIT REPORT (UPDATE REVENUE)" folder (all sub-folders) for PDFs
    last saved on or after CUTOFF (default 1 Nov 2026).
  * Keeps only the latest-saved file per company + FYE (catches "X - 30.04.2026" vs "X-30.04.2026",
    and small spelling differences such as SERVICE / SERVICES).
  * Uploads each new report to the private "audit-reports" bucket and adds a row as "pending".
  * If a still-pending report was re-saved with a newer file, replaces the PDF.
  * Never touches reports already downloaded or marked Not CCT Client (it prints them instead).

Run it on a computer that can see the Z: drive (Python 3.11+, no extra packages):

    set SUPABASE_URL=https://<project-ref>.supabase.co
    set SUPABASE_SERVICE_ROLE_KEY=<service role key from Supabase > Project Settings > API keys>
    python sync_reports.py                 # upload / update
    python sync_reports.py --dry-run       # show what would happen

Keep the service role key secret: never commit it or put it in index.html.
To run it automatically, add it to Windows Task Scheduler (e.g. every weekday at 6 pm).
"""

import argparse
import datetime as dt
import difflib
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

# (document type, folder on the Z: drive, file types to pick up)
REPORT_EXT = (".pdf",)
AWP_EXT = (".pdf", ".xlsx", ".xlsm", ".xls", ".docx", ".doc", ".zip")
SOURCES = [
    ("report", r"Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)", REPORT_EXT),
    ("awp", r"Z:\HQ\SharingFromAudit\HQ\3.0 Tax Dept (AWP)", AWP_EXT),
    ("awp", r"Z:\HQ\SharingFromAudit\Seremban", AWP_EXT),
]
CUTOFF = dt.datetime(2026, 11, 1, tzinfo=dt.timezone(dt.timedelta(hours=8)))  # Malaysia time
BUCKET = "audit-reports"
DATE_RE = re.compile(r"(\d{1,2})\.(\d{1,2})\.(\d{4})")
MIME = {".pdf": "application/pdf",
        ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ".xlsm": "application/vnd.ms-excel.sheet.macroEnabled.12",
        ".xls": "application/vnd.ms-excel",
        ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".doc": "application/msword",
        ".zip": "application/zip"}


SETTINGS_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "settings.env")


def load_settings():
    """Read KEY=value lines from settings.env next to this script (never commit that file)."""
    if not os.path.isfile(SETTINGS_FILE):
        return
    with open(SETTINGS_FILE, encoding="utf-8-sig") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            os.environ.setdefault(k.strip(), v.strip().strip('"'))


def env(name):
    v = os.environ.get(name, "").strip()
    if not v:
        sys.exit(f"{name} is missing. Put it in {SETTINGS_FILE} (see settings.example.env).")
    return v


def api(method, url, key, body=None, headers=None, raw=False):
    h = {"apikey": key}
    if not key.startswith("sb_"):  # legacy JWT service_role key also goes in Authorization
        h["Authorization"] = f"Bearer {key}"
    h.update(headers or {})
    data = None
    if body is not None:
        if isinstance(body, (bytes, bytearray)):
            data = body
        else:
            data = json.dumps(body).encode()
            h.setdefault("Content-Type", "application/json")
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            out = r.read()
            return out if raw else (json.loads(out) if out else None)
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"{method} {url} -> {e.code}: {e.read().decode(errors='replace')}") from None


def parse(fname):
    stem = os.path.splitext(fname)[0]
    m = DATE_RE.search(stem)
    fye = f"{m.group(3)}-{int(m.group(2)):02d}-{int(m.group(1)):02d}" if m else None
    company = re.split(r"\s*-?\s*(?:FYE\s*)?\d{1,2}\.\d{1,2}\.\d{4}", stem)[0].strip(" -").upper()
    return company, fye


def norm(s):
    return re.sub(r"[^A-Z0-9]", "", s.upper()).replace("SDNBHD", "")


def slug(s, n):
    return re.sub(r"[^A-Za-z0-9]", "", s)[:n]


def make_id(doc_type, company, fye, stem):
    if doc_type == "report":
        return "r_" + slug(company, 40) + "_" + (fye or "nodate").replace("-", "")
    # AWPs: several working papers per client are normal, so the file name is part of the id
    h = hashlib.sha1(norm(stem).encode()).hexdigest()[:8]
    return "a_" + slug(company, 30) + "_" + (fye or "nodate").replace("-", "") + "_" + h


def scan():
    files = []
    for doc_type, root, exts in SOURCES:
        if not os.path.isdir(root):
            print(f"  WARNING: folder not found, skipped: {root}")
            continue
        for dirpath, _, names in os.walk(root):
            for n in names:
                low = n.lower()
                if not low.endswith(exts) or n.startswith("~$"):
                    continue
                p = os.path.join(dirpath, n)
                try:
                    mtime = dt.datetime.fromtimestamp(os.path.getmtime(p), dt.timezone.utc)
                except OSError:
                    continue
                if mtime < CUTOFF:
                    continue
                rel = os.path.relpath(p, root).replace("\\", "/")
                company, fye = parse(n)
                fy = re.search(r"(20\d{2})", rel.split("/")[0])
                files.append({"doc_type": doc_type, "root": root, "path": p, "rel": rel, "file_name": n,
                              "stem": os.path.splitext(n)[0], "ext": os.path.splitext(n)[1].lower(),
                              "mtime": mtime, "company": company, "fye": fye,
                              "fy_folder": fy.group(1) if fy else (fye[:4] if fye else "")})
    # Keep only the latest-saved version: reports per company + FYE, AWPs per file name + FYE.
    files.sort(key=lambda f: f["mtime"], reverse=True)
    groups = []
    for f in files:
        key = norm(f["company"]) if f["doc_type"] == "report" else norm(f["stem"])
        for g in groups:
            g0 = g[0]
            gkey = norm(g0["company"]) if g0["doc_type"] == "report" else norm(g0["stem"])
            if g0["doc_type"] == f["doc_type"] and g0["fye"] == f["fye"] and \
                    difflib.SequenceMatcher(None, gkey, key).ratio() >= 0.9:
                g.append(f)
                break
        else:
            groups.append([f])
    return [g[0] for g in groups]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    load_settings()
    print(f"--- {dt.datetime.now():%Y-%m-%d %H:%M} sync started")
    url = env("SUPABASE_URL").rstrip("/")
    key = env("SUPABASE_SERVICE_ROLE_KEY")

    latest = scan()
    nr = sum(1 for f in latest if f["doc_type"] == "report")
    print(f"Found {nr} audit reports and {len(latest) - nr} AWPs saved since {CUTOFF:%d %b %Y} (latest version each).")

    existing = {r["id"]: r for r in api("GET", f"{url}/rest/v1/audit_reports?select=id,status,saved_at,storage_path", key) or []}
    added = replaced = skipped_done = unchanged = 0

    for f in latest:
        rid = make_id(f["doc_type"], f["company"], f["fye"], f["stem"])
        cur = existing.get(rid)
        if cur and cur["status"] != "pending":
            skipped_done += 1
            if cur.get("saved_at") and dt.datetime.fromisoformat(cur["saved_at"]) < f["mtime"].replace(microsecond=0):
                print(f"  NOTE: {f['company']} ({f['fye']}) was re-saved after it was {cur['status']} - left as is.")
            continue
        if cur and cur.get("saved_at") and dt.datetime.fromisoformat(cur["saved_at"]) >= f["mtime"].replace(microsecond=0) and cur.get("storage_path"):
            unchanged += 1
            continue

        obj = f"{rid}{f['ext']}"
        print(f"  {'replace' if cur else 'add'} {f['doc_type']}: {f['company']}  FYE {f['fye']}  ({f['rel']})")
        if args.dry_run:
            continue
        with open(f["path"], "rb") as fh:
            api("POST", f"{url}/storage/v1/object/{BUCKET}/{urllib.parse.quote(obj)}", key, fh.read(),
                {"Content-Type": MIME.get(f["ext"], "application/octet-stream"), "x-upsert": "true"})
        row = {"id": rid, "doc_type": f["doc_type"], "source_root": f["root"], "company": f["company"], "fye": f["fye"], "fy_folder": f["fy_folder"],
               "saved_at": f["mtime"].isoformat(), "file_name": f["file_name"], "source_path": f["rel"],
               "storage_path": obj, "status": "pending"}
        api("POST", f"{url}/rest/v1/audit_reports?on_conflict=id", key, [row],
            {"Prefer": "resolution=merge-duplicates,return=minimal"})
        if cur:
            replaced += 1
        else:
            added += 1

    print(f"Done. Added {added}, replaced {replaced}, unchanged {unchanged}, already handled {skipped_done}."
          + (" (dry run - nothing uploaded)" if args.dry_run else ""))


if __name__ == "__main__":
    main()
