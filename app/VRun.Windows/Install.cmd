@echo off
setlocal
set "APP=%~dp0VRun"
set "TARGET=%LOCALAPPDATA%\Programs\VRun"
if not exist "%APP%\runtime\python.exe" goto :bad
if not exist "%APP%\VRun.exe" goto :bad
if exist "%TARGET%\" if not exist "%TARGET%\.vrun-installed" (
  echo Destination already exists. Please use the portable version or move the old folder.
  goto :bad
)
tasklist /FI "IMAGENAME eq VRun.exe" /NH | find /I "VRun.exe" >nul
if not errorlevel 1 (
  echo Please close VRun before installing an update.
  goto :bad
)
echo Installing VRun to "%TARGET%" ...
robocopy "%APP%" "%TARGET%" /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP
if errorlevel 8 goto :bad
echo VRun > "%TARGET%\.vrun-installed"
powershell.exe -NoProfile -NonInteractive -Command "$ws=New-Object -ComObject WScript.Shell; $link=$ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Programs')) 'VRun.lnk')); $link.TargetPath=Join-Path $env:TARGET 'VRun.exe'; $link.WorkingDirectory=$env:TARGET; $link.Save()"
if errorlevel 1 goto :bad
start "" "%TARGET%\VRun.exe"
exit /b 0
:bad
echo Installation incomplete. Extract the entire ZIP first or run VRun\VRun.exe directly.
pause
exit /b 1
