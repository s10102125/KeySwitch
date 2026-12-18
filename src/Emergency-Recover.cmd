@echo off
setlocal
set "APP=%ProgramFiles%\KeySwitch\KeySwitch.ps1"
if not exist "%APP%" (
  echo KeySwitch is not installed.
  pause
  exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%APP%" -Recover
