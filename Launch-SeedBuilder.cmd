@echo off
REM Launch-SeedBuilder.cmd - double-click launcher for the Veeam Appliance Seed Builder.
REM WinForms needs -STA; -ExecutionPolicy Bypass applies to this process only.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0SeedBuilder.ps1"
if errorlevel 1 (
    echo.
    echo The Seed Builder exited with an error. To see the details, run it from a
    echo PowerShell window instead of double-clicking:
    echo     powershell -NoProfile -ExecutionPolicy Bypass -STA -File ".\SeedBuilder.ps1"
    pause
)
endlocal
