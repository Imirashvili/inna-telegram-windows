@echo off
setlocal
powershell.exe -NoProfile -STA -File "%~dp0service.ps1" -Action Setup
if errorlevel 1 pause
