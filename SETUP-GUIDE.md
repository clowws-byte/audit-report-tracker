# Setup guide: GitHub, then Supabase

> **Status (6 Dec 2026):** Parts A and B are done. Repo `clowws-byte/audit-report-tracker`, Pages on `main`,
> Supabase project `audit-report-tracker` (ref `lmwnqbnzkujlljzjdjyh`) with the table, private bucket and
> `reports` function (JWT check off). Only **Part C** (run the sync script) remains.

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

## Part C — Upload the PDFs from the Z: drive

**C1. Install Python** (skip if `python --version` shows 3.11 or newer)
- https://www.python.org/downloads/ → install, ticking **Add python.exe to PATH**.

**C2. Save the two values on your PC** (once)
Open **Command Prompt** and run, with your own values:

```bat
setx SUPABASE_URL "https://abcdxyz.supabase.co"
setx SUPABASE_SERVICE_ROLE_KEY "paste-the-service-role-key-here"
```

Close Command Prompt and open a new one.

**C3. Test, then upload**

```bat
cd "C:\path\to\unzipped\audit-report-tracker\scripts"
python sync_reports.py --dry-run
```

It should list about 73 reports as `add`. If that looks right:

```bat
python sync_reports.py
```

It ends with `Done. Added 73 …`. (You can also double-click `run_sync.bat`.)

**C4. Keep it up to date automatically (optional)**
Task Scheduler → **Create Basic Task** → name `Audit report sync` → Daily (or weekdays) at 6:00 pm →
**Start a program** → Program: the full path to `scripts\run_sync.bat` → Add argument: `--auto` → Finish.
The PC must be on and able to see the Z: drive at that time.

---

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
| Sync says "Set the SUPABASE_URL…" | Redo C2 and open a **new** Command Prompt. |
| Sync error 403 / 401 | You used the publishable/anon key; use the **service_role** (secret) key. |
