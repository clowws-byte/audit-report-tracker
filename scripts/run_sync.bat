@echo off
REM Uploads new final audit reports from the Z: drive to the Audit Report Tracker.
REM One-time setup (Command Prompt, then close and reopen it):
REM   setx SUPABASE_URL "https://<project-ref>.supabase.co"
REM   setx SUPABASE_SERVICE_ROLE_KEY "<service role / secret key>"
REM Never put the key in this file or upload it to GitHub.

if "%SUPABASE_URL%"=="" (
  echo SUPABASE_URL is not set. See the comments at the top of this file.
  pause
  exit /b 1
)
if "%SUPABASE_SERVICE_ROLE_KEY%"=="" (
  echo SUPABASE_SERVICE_ROLE_KEY is not set. See the comments at the top of this file.
  pause
  exit /b 1
)

cd /d "%~dp0"
if /i "%1"=="--auto" (
  python sync_reports.py >> sync_log.txt 2>&1
) else (
  python sync_reports.py %*
  pause
)
