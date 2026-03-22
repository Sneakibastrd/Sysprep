@echo off
PowerShell -NoProfile -ExecutionPolicy Bypass -Command ^
 "Start-Process PowerShell -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File ""%~dp0Prep-And-Sysprep.ps1""' -Verb RunAs"
