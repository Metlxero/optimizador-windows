@echo off
rem Prueba el clonador con dos discos virtuales. No toca ningun disco fisico. Pide administrador.
set "RUTA=%~dp0PruebasClonador.ps1"
if not exist "%RUTA%" goto falta
if not exist "%~dp0Clonador.ps1" goto falta
powershell -NoProfile -Command "try { Start-Process powershell.exe -Verb RunAs -ErrorAction Stop -ArgumentList ('-NoProfile -NoExit -ExecutionPolicy Bypass -File \"' + $env:RUTA + '\"') } catch { Write-Host $_.Exception.Message; exit 1 }"
if errorlevel 1 (
  echo No se pudo abrir como administrador. No se ejecuto nada.
  pause
)
exit /b
:falta
echo Faltan archivos. Copia toda la carpeta.
pause
exit /b 1
