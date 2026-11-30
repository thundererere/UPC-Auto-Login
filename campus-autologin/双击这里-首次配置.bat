@echo off
title UPC Campus Network Auto Login
cd /d "%~dp0"
echo.
echo  ============================================
echo   UPC Campus Network Auto Login
echo  ============================================
echo.

if not exist "%~dp0setup.ps1" (
    echo  [ERROR] setup.ps1 not found.
    echo  Please EXTRACT the whole zip into a folder first,
    echo  then double-click this file again.
    echo.
    pause
    exit /b 1
)

if exist "%~dp0config.json" (
    echo  Already configured. Reconnecting now...
    echo.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0upc-login.ps1" -NoDebounce -MaxWaitSec 60 -IntervalSec 10
) else (
    echo  First time setup. Please follow the on-screen guide.
    echo  The guide itself is in Chinese.
    echo  If your antivirus warns you, choose Allow / Run anyway.
    echo  Do NOT close this window during setup.
    echo.
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1"
)

echo.
echo  --------------------------------------------
echo  Done. You can close this window now.
echo  From now on the internet connects automatically
echo  after Windows login or wake-up. For Chinese guide,
echo  see the README.md or the txt file in this folder.
echo.
pause
