@echo off
REM Removes the scheduled upload and the installed files.
schtasks /Delete /F /TN "Audit Report and AWP Tracker sync" >nul 2>&1
echo Scheduled upload removed.
cd /d "%TEMP%"
rmdir /s /q "%LOCALAPPDATA%\AuditTracker" 2>nul
echo Files removed.
pause
