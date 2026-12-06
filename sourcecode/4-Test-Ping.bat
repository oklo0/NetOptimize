@echo off
title NetOptimize - Ping Test
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action ping -Pause
