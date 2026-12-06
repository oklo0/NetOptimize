@echo off
title NetOptimize - Language / Yazyk
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action lang -Pause
