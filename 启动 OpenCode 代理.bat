@echo off
rem 双击本文件即可打开图形界面并自动启动代理
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gui.ps1"
