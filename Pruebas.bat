@echo off
rem Ejecuta las pruebas SIN administrador.
powershell -NoProfile -NoExit -ExecutionPolicy Bypass -File "%~dp0Pruebas.ps1"
