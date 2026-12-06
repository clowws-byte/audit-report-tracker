@echo off
REM Audit Report and AWP Tracker - one-click setup for the office PC.
REM Copies the uploader to your user folder, schedules it every hour (9 AM - 9 PM, hidden),
REM and runs the first upload now so you can see it work.

setlocal
set "DEST=%LOCALAPPDATA%\AuditTracker"
set "TASK=Audit Report and AWP Tracker sync"

echo.
echo  Audit Report and AWP Tracker - setup
echo  ------------------------------------
if not exist "%~dp0settings.txt" (
  echo  settings.txt is missing next to install.bat. Keep all files from the zip together.
  pause & exit /b 1
)
if not exist "Z:\" (
  echo  WARNING: the Z: drive is not available right now. Setup continues; uploads start once Z: is connected.
)

if not exist "%DEST%" mkdir "%DEST%"
copy /y "%~dp0sync.ps1" "%DEST%\" >nul
copy /y "%~dp0run_hidden.vbs" "%DEST%\" >nul
copy /y "%~dp0settings.txt" "%DEST%\" >nul
copy /y "%~dp0uninstall.bat" "%DEST%\" >nul
echo  Installed to %DEST%

schtasks /Create /F /TN "%TASK%" /SC DAILY /ST 09:00 /RI 60 /DU 12:00 /TR "wscript.exe \"%DEST%\run_hidden.vbs\"" >nul
if errorlevel 1 (
  echo  Could not create the scheduled task. Please send a screenshot of this window.
) else (
  echo  Scheduled: every hour from 9 AM to 9 PM, hidden, while you are signed in.
)

echo.
echo  Running the first upload now (this can take a few minutes)...
echo.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%DEST%\sync.ps1"
echo.
echo  Finished. The log is at %DEST%\sync_log.txt
echo  You can close this window and delete the zip.
pause
