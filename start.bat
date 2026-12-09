@echo off
chcp 65001 >nul
title OpenCode session-header local proxy
cd /d "%~dp0"
node proxy.mjs
echo.
echo Proxy exited. Press any key to close.
pause >nul
