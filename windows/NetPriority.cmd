@echo off
rem Double-click to start NetPriority (asks for administrator rights)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "%~dp0NetPriority.ps1"
