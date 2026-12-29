@echo off
setlocal
cd /d "%~dp0VRun" || goto :bad
if not exist "runtime\python.exe" goto :bad
if not exist "iphone_setup.py" goto :bad
if not exist "VRun.exe" goto :bad
if /I "%~1"=="test" goto :test
runtime\python.exe -X utf8 -B -u iphone_setup.py
if errorlevel 1 goto :failed
start "" "%CD%\VRun.exe" --iphone
exit /b %errorlevel%
:test
runtime\python.exe -X utf8 -B -u iphone_setup.py --check
exit /b %errorlevel%
:bad
echo Extract the entire ZIP before running Start-iPhone.cmd.
:failed
if "%~1"=="" pause
exit /b 1
