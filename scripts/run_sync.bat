@echo off
REM Audit Report and AWP Tracker - upload new files from the Z: drive.
REM Settings: put the Supabase key in settings.env in this folder (copy settings.example.env).
REM   run_sync.bat          run now and show the result
REM   run_sync.bat --auto   for Task Scheduler: no pause, output added to sync_log.txt

cd /d "%~dp0"
if not exist settings.env (
  if "%SUPABASE_SERVICE_ROLE_KEY%"=="" (
    echo settings.env not found. Copy settings.example.env to settings.env and fill in the key.
    if /i not "%1"=="--auto" pause
    exit /b 1
  )
)

if /i "%1"=="--auto" (
  python sync_reports.py >> sync_log.txt 2>&1
) else (
  python sync_reports.py %2 %3
  pause
)
