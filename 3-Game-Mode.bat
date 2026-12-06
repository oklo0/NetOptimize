@echo off
title NetOptimize - Game Mode (step 3)
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action game -Pause
