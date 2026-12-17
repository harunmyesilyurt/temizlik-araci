@echo off
rem Masaustune "Temizlik Araci" kisayolu olusturur
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command ^
  "$d=[Environment]::GetFolderPath('Desktop'); $s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $d 'Temizlik Araci.lnk'));" ^
  "$s.TargetPath=Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe';" ^
  "$s.Arguments='-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"%~dp0Temizlik.ps1\"';" ^
  "$s.WorkingDirectory='%~dp0'; $s.IconLocation=Join-Path $env:windir 'System32\cleanmgr.exe,0'; $s.Save();" ^
  "Write-Host 'Masaustune kisayol olusturuldu.'"
pause
