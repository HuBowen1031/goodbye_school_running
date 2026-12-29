@echo off
setlocal
cd /d "%~dp0"
runtime\python.exe -X utf8 -B selftest.py
set "rc=%errorlevel%"
if not "%rc%"=="0" echo Self-test failed - please check the message above.
if "%~1"=="" pause
exit /b %rc%
