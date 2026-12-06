@echo off
title NetOptimize - Optimize
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NetOptimize.ps1" -Action step1
