@echo off
title UPC Auto Login - Update Account
cd /d "%~dp0"
echo.
echo  ============================================
echo   UPC Auto Login - Update Account / Password
echo  ============================================
echo.
echo  Use this when you change your password or
echo  need to fix your student ID / carrier.
echo  Your current settings will be overwritten.
echo.
echo  If your antivirus warns you, choose Allow.
echo.
echo.

if not exist "%~dp0setup.ps1" (
    echo  [ERROR] setup.ps1 not found.
    echo  Please EXTRACT the whole zip into a folder first.
    echo.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup.ps1"

echo.
echo  --------------------------------------------
echo  Done. You can close this window now.
echo  For the Chinese guide, see README.md or the
echo  txt file in this folder.
echo.
pause
