@echo off
setlocal
cd /d "%~dp0"
echo Stop VRun and connect ONLY the original iPhone before continuing.
choice /M "Clear simulated location on the connected iPhone"
if errorlevel 2 exit /b 1
runtime\python.exe -X utf8 -B -m vrun panic-clear
set "rc=%errorlevel%"
pause
exit /b %rc%
