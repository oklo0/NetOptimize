@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Measure-Latency.ps1" -Baseline %*
pause
