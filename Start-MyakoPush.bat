@echo off
chcp 65001 >nul
setlocal
set "PYTHONUTF8=1"
set "PYTHONIOENCODING=utf-8"
set "MYAKOPUSH_ROOT=%~dp0..\MyakoPush"
if not exist "%MYAKOPUSH_ROOT%\.venv\Scripts\python.exe" (
    echo Ошибка: не найден Python сервера MyakoPush. Проверьте папку MyakoPush рядом с MyakoGram.
    set "MYAKOPUSH_RESULT=1"
    goto finish
)
"%MYAKOPUSH_ROOT%\.venv\Scripts\python.exe" "%~dp0build-system\myakopush_launcher.py" --root "%MYAKOPUSH_ROOT%"
set "MYAKOPUSH_RESULT=%ERRORLEVEL%"
:finish
echo(
if /I not "%~1"=="--no-pause" pause
exit /b %MYAKOPUSH_RESULT%
