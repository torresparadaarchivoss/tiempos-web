@echo off
rem Actualiza Tiempos desde el DWH. Tarea programada "Tiempos DWH to Supabase" (diario 9:00).
rem Usa el entorno propio worker\.venv (versiones en worker\requirements.lock.txt); si no existe, el python global.
rem Controles de calidad por pais dentro de actualizar_tiempos.py: un pais con datos raros no se carga.
cd /d "%~dp0\.."
set PY=worker\.venv\Scripts\python.exe
if not exist "%PY%" set PY=python
echo ==== %date% %time% >> worker\actualizar_tiempos.log
"%PY%" -X utf8 worker\actualizar_tiempos.py >> worker\actualizar_tiempos.log 2>&1
if errorlevel 1 goto fallo
echo OK %date% %time%> worker\estado_ultima_carga.txt
powershell -NoProfile -ExecutionPolicy Bypass -File worker\aviso.ps1 OK >nul 2>&1
exit /b 0
:fallo
echo FALLO %date% %time%> worker\estado_ultima_carga.txt
powershell -NoProfile -ExecutionPolicy Bypass -File worker\aviso.ps1 FALLO >nul 2>&1
exit /b 1
