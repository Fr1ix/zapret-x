@echo off
setlocal EnableExtensions
title ZAPRET X - uninstall
cd /d "%~dp0"

net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo Requesting administrator rights...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -Verb RunAs" >nul 2>&1
    exit /b
)

echo.
echo   Stopping bypass and removing service...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0zapret.ps1" stop
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0zapret.ps1" uninstall
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0zapret.ps1" dns off

echo.
echo   Done. You can delete this folder now.
echo.
pause
