@echo off
rem Diagnostico de solo lectura. Pide administrador para poder leer el estado del disco.
set "RUTA=%~dp0Diagnostico.ps1"
if not exist "%~dp0Comun.ps1" set "RUTA=falta"
if not exist "%RUTA%" (
  echo Faltan archivos. Copia Diagnostico.ps1 y Comun.ps1 junto a este .bat.
  pause
  exit /b 1
)
powershell -NoProfile -Command "try { Start-Process powershell.exe -Verb RunAs -ErrorAction Stop -ArgumentList ('-NoProfile -NoExit -ExecutionPolicy Bypass -File \"' + $env:RUTA + '\"') } catch { Write-Host $_.Exception.Message; exit 1 }"
if errorlevel 1 (
  echo No se pudo abrir como administrador. No se ejecuto nada.
  pause
)
