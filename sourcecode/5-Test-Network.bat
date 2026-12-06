@echo off
title NetOptimize - Network Rating
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action rate -Bufferbloat -Pause
