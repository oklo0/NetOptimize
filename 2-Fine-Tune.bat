@echo off
title NetOptimize - Fine Tune (step 2)
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action finetune -Pause
