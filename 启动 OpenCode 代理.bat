@echo off
rem OpenCode Translate Proxy - GUI launcher
start "" powershell.exe -NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gui.ps1"