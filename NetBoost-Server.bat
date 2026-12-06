@echo off
title NetOptimize - NetBoost Server
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action server
