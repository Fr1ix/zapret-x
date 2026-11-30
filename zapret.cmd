@echo off
setlocal EnableExtensions
title ZAPRET X
cd /d "%~dp0"

net session >nul 2>&1
if not "%errorlevel%"=="0" (
    echo Requesting administrator rights...
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~f0' -ArgumentList '%*' -Verb RunAs" >nul 2>&1
    exit /b
)

if "%~1"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0zapret.ps1" menu
    echo.
    pause
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0zapret.ps1" %*
)
exit /b
