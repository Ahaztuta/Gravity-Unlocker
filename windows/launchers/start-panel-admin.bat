@echo off
chcp 65001 >nul
cd /d "%~dp0"
powershell -NoProfile -Command "Start-Process -FilePath '%~dp0gravity.exe' -ArgumentList 'ui' -Verb RunAs"
if errorlevel 1 pause
