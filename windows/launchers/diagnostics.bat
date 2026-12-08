@echo off
chcp 65001 >nul
cd /d "%~dp0"
set REPORT=%~dp0diagnostics.txt
echo Gravity Unlocker: selftest > "%REPORT%"
gravity.exe selftest >> "%REPORT%" 2>&1
echo. >> "%REPORT%"
echo ---- profiles ---- >> "%REPORT%"
gravity.exe profiles >> "%REPORT%" 2>&1
echo. >> "%REPORT%"
echo ---- installations ---- >> "%REPORT%"
gravity.exe scan >> "%REPORT%" 2>&1
notepad "%REPORT%"
