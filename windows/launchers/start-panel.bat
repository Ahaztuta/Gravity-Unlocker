@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo Gravity Unlocker
echo.
if not "%~1"=="" (
  gravity.exe ui --roots "%~1"
) else (
  gravity.exe ui
)
if errorlevel 1 pause
