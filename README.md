# Audit Report Tracker

Tracks final audit reports saved to
`Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)` from 1 Nov 2026 onward.

- **Page 1 · Audit Report** and **Page 2 · Audit AWP** – Saved on, Company, FYE, Folder, with **Download** and **Not CCT Client**.
- **Page 3 · Downloaded Audit Report** and **Page 4 · Downloaded Audit AWP** – what was done, by whom (CCTaxLab login) and when; admins can Restore.

Sources (see `SOURCES` in `scripts/sync_reports.py`):
- Audit reports (PDF): `Z:\HQ\SharingFromAudit\AuditReportHQ\7. FINAL AUDIT REPORT (UPDATE REVENUE)`
- Audit AWPs (PDF, Excel, Word, ZIP): `Z:\HQ\SharingFromAudit\HQ\3.0 Tax Dept (AWP)` and `Z:\HQ\SharingFromAudit\Seremban`
- Either action deletes the PDF from storage once it is recorded.

Staff sign in to the **CCTaxLab portal** first; this page reuses that sign-in (same address, clowws-byte.github.io), like the June FYE pipeline. It opens from the *HQ Audit Report Tracker* tile in CCT TrackWise. Only approved CCTaxLab staff
(`portal_profiles.status = 'approved'`) can see or act on reports.

## How it fits together

| Part | Where | What |
|---|---|---|
| `index.html` | GitHub Pages | The page. Signs in against the CCTaxLab Supabase project. |
| `supabase/functions/reports` | Audit Report Tracker Supabase project | Checks the CCTaxLab login, lists reports, serves PDFs, records actions. |
| `supabase/migrations` | Audit Report Tracker Supabase project | `audit_reports` table (RLS on, no browser access) and private `audit-reports` bucket. |
| `scripts/sync_reports.py` | A PC that can see the Z: drive | Uploads new reports (latest version per company + FYE). |

No client PDFs or keys are stored in this repository.

## Setup

1. **Database** – apply `supabase/migrations/20261205000000_init.sql` to the tracker project.
2. **Function** – deploy `supabase/functions/reports` with JWT verification **off**
   (it checks the CCTaxLab login itself). Optional secret `ALLOWED_ORIGINS`
   (default `https://clowws-byte.github.io`).
3. **Page** – in `index.html` set `FN_URL` to `https://<tracker-ref>.supabase.co/functions/v1/reports`,
   then enable GitHub Pages (Settings → Pages → Deploy from branch → `main` / root).
   Served from `clowws-byte.github.io`, it shares the CCTaxLab portal sign-in.
4. **Reports** – on a PC with the Z: drive:

   ```bat
   set SUPABASE_URL=https://<tracker-ref>.supabase.co
   set SUPABASE_SERVICE_ROLE_KEY=<service role key>
   python scripts\sync_reports.py --dry-run
   python scripts\sync_reports.py
   ```

   Schedule it in Windows Task Scheduler to pick up new reports automatically.
