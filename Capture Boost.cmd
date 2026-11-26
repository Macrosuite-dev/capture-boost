@echo off
rem Double-click to open Capture Boost. Everything it needs is in this folder.
title Capture Boost
cd /d "%~dp0"
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0CaptureBoost.ps1" %*
if errorlevel 1 pause
