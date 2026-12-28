@echo off
setlocal
powershell.exe -NoProfile -STA -File "%~dp0service.ps1" -Action Run
if errorlevel 1 pause
