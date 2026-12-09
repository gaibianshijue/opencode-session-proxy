@echo off
cd /d "%~dp0"
set "LOG=%~dp0.gui-diag.log"
echo [diag] start %DATE% %TIME%> "%LOG%"
powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -File "%~dp0gui.ps1" >> "%LOG%" 2>&1
echo [diag] exit=%ERRORLEVEL%>> "%LOG%"
type "%LOG%"
pause