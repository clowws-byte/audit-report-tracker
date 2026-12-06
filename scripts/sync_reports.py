"""
Sync final audit reports from the Z: drive into the Audit Report Tracker (Supabase).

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
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

ROOT = r"Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)"
CUTOFF = dt.datetime(2026, 11, 1, tzinfo=dt.timezone(dt.timedelta(hours=8)))  # Malaysia time
BUCKET = "audit-reports"
DATE_RE = re.compile(r"(\d{1,2})\.(\d{1,2})\.(\d{4})")


def env(name):
    v = os.environ.get(name, "").strip()
    if not v:
        sys.exit(f"Set the {name} environment variable first.")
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
    stem = fname[:-4]
    m = DATE_RE.search(stem)
    fye = f"{m.group(3)}-{int(m.group(2)):02d}-{int(m.group(1)):02d}" if m else None
    company = re.split(r"\s*-?\s*(?:FYE\s*)?\d{1,2}\.\d{1,2}\.\d{4}", stem)[0].strip(" -").upper()
    return company, fye


def norm(s):
    return re.sub(r"[^A-Z0-9]", "", s.upper()).replace("SDNBHD", "")


def make_id(company, fye):
    return "r_" + re.sub(r"[^A-Za-z0-9]", "", company)[:40] + "_" + (fye or "nodate").replace("-", "")


def scan():
    files = []
    for dirpath, _, names in os.walk(ROOT):
        for n in names:
            if not n.lower().endswith(".pdf") or n.startswith("~$"):
                continue
            p = os.path.join(dirpath, n)
            try:
                mtime = dt.datetime.fromtimestamp(os.path.getmtime(p), dt.timezone.utc)
            except OSError:
                continue
            if mtime < CUTOFF:
                continue
            rel = os.path.relpath(p, ROOT).replace("\\", "/")
            top = rel.split("/")[0]
            fy = re.search(r"(\d{4})", top)
            company, fye = parse(n)
            files.append({"path": p, "rel": rel, "file_name": n, "mtime": mtime,
                          "company": company, "fye": fye, "fy_folder": fy.group(1) if fy else top})
    # latest version per company + FYE
    files.sort(key=lambda f: f["mtime"], reverse=True)
    groups = []
    for f in files:
        for g in groups:
            if g[0]["fye"] == f["fye"] and difflib.SequenceMatcher(None, norm(g[0]["company"]), norm(f["company"])).ratio() >= 0.9:
                g.append(f)
                break
        else:
            groups.append([f])
    return [g[0] for g in groups]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    url = env("SUPABASE_URL").rstrip("/")
    key = env("SUPABASE_SERVICE_ROLE_KEY")

    latest = scan()
    print(f"Found {len(latest)} reports saved since {CUTOFF:%d %b %Y} (latest version each).")

    existing = {r["id"]: r for r in api("GET", f"{url}/rest/v1/audit_reports?select=id,status,saved_at,storage_path", key) or []}
    added = replaced = skipped_done = unchanged = 0

    for f in latest:
        rid = make_id(f["company"], f["fye"])
        cur = existing.get(rid)
        if cur and cur["status"] != "pending":
            skipped_done += 1
            if cur.get("saved_at") and dt.datetime.fromisoformat(cur["saved_at"]) < f["mtime"].replace(microsecond=0):
                print(f"  NOTE: {f['company']} ({f['fye']}) was re-saved after it was {cur['status']} - left as is.")
            continue
        if cur and cur.get("saved_at") and dt.datetime.fromisoformat(cur["saved_at"]) >= f["mtime"].replace(microsecond=0) and cur.get("storage_path"):
            unchanged += 1
            continue

        obj = f"{rid}.pdf"
        print(f"  {'replace' if cur else 'add'}: {f['company']}  FYE {f['fye']}  ({f['rel']})")
        if args.dry_run:
            continue
        with open(f["path"], "rb") as fh:
            api("POST", f"{url}/storage/v1/object/{BUCKET}/{urllib.parse.quote(obj)}", key, fh.read(),
                {"Content-Type": "application/pdf", "x-upsert": "true"})
        row = {"id": rid, "company": f["company"], "fye": f["fye"], "fy_folder": f["fy_folder"],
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
