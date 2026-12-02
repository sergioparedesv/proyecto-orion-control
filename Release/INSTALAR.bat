@echo off
rem ORION NetControl - instalador automatico (doble clic)
rem Descarga e instala la ultima version. Si no hay una publicada, instala
rem las herramientas necesarias, compila la app y la instala.
title ORION NetControl - Instalador
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0instalar.ps1" %*
echo.
pause
