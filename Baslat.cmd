@echo off
rem Temizlik Aracini baslatir (konsol penceresi gizli acilir)
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0Temizlik.ps1"
