# Setup guide: GitHub, then Supabase

> **Status (6 Dec 2026):** Parts A and B are done. Repo `clowws-byte/audit-report-tracker`, Pages on `main`,
> Supabase project `audit-report-tracker` (ref `lmwnqbnzkujlljzjdjyh`) with the table, private bucket and
> `reports` function (JWT check off). Only **Part C** (automatic upload from the Z: drive) remains.

About 30–40 minutes. You need: your GitHub login (clowws-byte), your Supabase login,
and a Windows PC that can open the Z: drive.

---

## Part A — GitHub (put the code online)

**A1. Create the repo**
1. Go to https://github.com/new
2. Repository name: `audit-report-tracker`
3. Choose **Public** (needed for free GitHub Pages; the repo holds no PDFs or keys).
4. Leave "Add a README" **unticked**. Click **Create repository**.

**A2. Upload the files**
1. Unzip `audit-report-tracker.zip` on your PC.
2. On the new repo page, click **uploading an existing file**.
3. Open the unzipped `audit-report-tracker` folder, select **everything inside it**
   (`index.html`, `README.md`, `SETUP-GUIDE.md`, `.gitignore`, and the `scripts` and `supabase` folders)
   and drag it onto the page. Wait until every file is listed.
4. Commit message: `First version` → **Commit changes**.
5. Check the repo shows `supabase/functions/reports/index.ts` and `scripts/sync_reports.py`.

**A3. Turn on GitHub Pages**
1. Repo → **Settings** → **Pages** (left menu).
2. Source: **Deploy from a branch**. Branch: **main**, folder **/ (root)** → **Save**.
3. After 1–2 minutes the page is at `https://clowws-byte.github.io/audit-report-tracker/`.
   It will say **Not configured** for now. That's expected; Part B step B5 fixes it.

---

## Part B — Supabase (database, PDF storage, login check)

**B1. Create the project**
1. https://supabase.com/dashboard → **New project**.
2. Organization: the one with your CCTaxLab project. Name: `Audit Report Tracker`.
3. Set a database password (save it in your password manager). Region: **Southeast Asia (Singapore)**.
4. Click **Create new project** and wait until it says it's ready (2–3 minutes).

**B2. Create the table and the private bucket**
1. Left menu → **SQL Editor** → **New query**.
2. On GitHub, open `supabase/migrations/20261205000000_init.sql`, click **Raw**, copy all of it.
3. Paste into the SQL editor → **Run**. You should see "Success. No rows returned".
4. Check: **Table Editor** shows `audit_reports`; **Storage** shows bucket `audit-reports` marked **Private**.

**B3. Deploy the login-check function**
1. Left menu → **Edge Functions** → **Deploy a new function** → **Via Editor**.
2. Function name: `reports` (exactly this).
3. Delete the sample code. On GitHub open `supabase/functions/reports/index.ts` → **Raw** → copy all → paste.
4. Click **Deploy function**.
5. Open the `reports` function → **Details / Settings** → turn **OFF** "Enforce JWT verification"
   (sometimes shown as "Verify JWT") → **Save**.
   The function does its own check against CCTaxLab logins, so this must be off.

**B4. Copy two values** (Project Settings → **API** / **API Keys**)
- **Project URL**, e.g. `https://abcdxyz.supabase.co`
- **service_role** key (or **Secret key**). Treat it like a password: never paste it into GitHub or `index.html`.

**B5. Point the page at the function**
1. On GitHub open `index.html` → pencil icon (Edit).
2. Find the line
   `const FN_URL = 'https://YOUR-PROJECT-REF.supabase.co/functions/v1/reports';`
   and replace `https://YOUR-PROJECT-REF.supabase.co` with your Project URL from B4.
   Example: `const FN_URL = 'https://abcdxyz.supabase.co/functions/v1/reports';`
3. **Commit changes**. Wait about a minute for Pages to update.

---

## Part C — Automatic upload from the Z: drive

Run this on **one PC that is usually on during office hours and can open the Z: drive**.

**C1. Install Python** — https://www.python.org/downloads/ (3.11 or newer), tick **Add python.exe to PATH**.
Check in Command Prompt: `python --version`.

**C2. Put the scripts on that PC** — GitHub → Code → Download ZIP → unzip to a fixed place,
e.g. `C:\AuditTracker\`. You need the `scripts` folder: `C:\AuditTracker\scripts\`.

**C3. Add the key** — in `scripts`, copy `settings.example.env` to `settings.env`, open it in Notepad and paste the
Supabase **Secret (service_role)** key (Supabase → audit-report-tracker → Project Settings → API Keys). Save.
This file stays on this PC only.

**C4. First run by hand** — double-click `run_sync.bat`. It lists what it uploads and ends with `Done. Added …`.
Check the tracker: buttons change from "File pending sync" to **Download**.

**C5. Schedule it** — Start → **Task Scheduler** → **Create Task…** (not Basic):
- *General*: Name `Audit Report and AWP Tracker sync`; **Run only when user is logged on**
  (needed so the task can see the Z: drive).
- *Triggers* → New: **Daily**, start 9:00 AM; tick **Repeat task every 1 hour** for a duration of **12 hours**. OK.
- *Actions* → New: Program `C:\AuditTracker\scripts\run_sync.bat`, Add arguments `--auto`,
  Start in `C:\AuditTracker\scripts`. OK.
- *Conditions*: untick "Start the task only if the computer is on AC power".
- *Settings*: tick "Run task as soon as possible after a scheduled start is missed". OK.

**C6. Check it works** — in Task Scheduler right-click the task → **Run**. Open `scripts\sync_log.txt`:
the newest lines show the time, what was found and `Done. …`.

## Part D — Check it

1. Sign in to the CCTaxLab portal, then open `https://clowws-byte.github.io/audit-report-tracker/`
   (or sign in on that page with your CCTaxLab email and password).
2. Page 1 should list the reports. Download one, then check it appears on Page 2 with your CCTaxLab login.
3. As a CCTaxLab admin, Restore it from Page 2. It returns to Page 1 as "PDF pending sync";
   run the sync once and Download works again.

**If something goes wrong**
| You see | Fix |
|---|---|
| "Not configured" | Step B5: `FN_URL` still has `YOUR-PROJECT-REF`. |
| "Failed to fetch" / CORS error | The page must be opened from `https://clowws-byte.github.io/...`, and B3 step 5 (JWT off) must be done. |
| "Your CCTaxLab account is not approved" | Approve the account in the CCTaxLab portal (portal_profiles status = approved). |
| Sync says "SUPABASE_SERVICE_ROLE_KEY is missing" | Step C3: `settings.env` is missing or the key line is empty. |
| Sync error 403 / 401 | You used the publishable/anon key; use the **service_role** (secret) key. |
