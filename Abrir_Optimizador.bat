@echo off
rem Abre la ventana del optimizador como administrador. Los archivos .ps1 deben estar en esta misma carpeta.
set "RUTA=%~dp0VentanaOptimizador.ps1"
if not exist "%RUTA%" goto falta
if not exist "%~dp0OptimizadorW11.ps1" goto falta
if not exist "%~dp0Comun.ps1" goto falta
if not exist "%~dp0Diagnostico.ps1" goto falta
if not exist "%~dp0PulsoDisco.ps1" goto falta
if not exist "%~dp0Clonador.ps1" goto falta
powershell -NoProfile -Command "try { Start-Process powershell.exe -Verb RunAs -ErrorAction Stop -ArgumentList ('-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File \"' + $env:RUTA + '\"') } catch { Write-Host $_.Exception.Message; exit 1 }"
if errorlevel 1 (
  echo No se pudo abrir como administrador. No se ejecuto nada.
  pause
)
exit /b
:falta
echo Faltan archivos. Copia toda la carpeta: VentanaOptimizador.ps1, OptimizadorW11.ps1, Comun.ps1, Diagnostico.ps1, PulsoDisco.ps1 y Clonador.ps1.
pause
exit /b 1
