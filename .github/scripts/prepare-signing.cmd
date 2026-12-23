@echo off
rem Double-click me. Finds the Git Bash that belongs to git.exe and runs prepare-signing.sh. ASCII only.
set "BASH="
for /f "delims=" %%g in ('where git 2^>nul') do if exist "%%~dpg..\bin\bash.exe" set "BASH=%%~dpg..\bin\bash.exe"
if not defined BASH echo Git Bash not found. & pause & exit /b 1
"%BASH%" --login "%~dp0prepare-signing.sh" %*
pause
