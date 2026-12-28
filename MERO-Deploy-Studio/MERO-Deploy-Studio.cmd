@echo off
rem MERO Deploy Studio
rem Double-click to open, or drag a package folder onto this file.
rem The first run puts a shortcut in the main folder and moves this file into Template.
rem If it cannot start, the reason opens in Notepad.

set "NoDefaultCurrentDirectoryInExePath=1"
set "APP=%~dp0"
if exist "%~dp0Template\MERO-Deploy-Studio.ps1" set "APP=%~dp0Template\"
if not exist "%APP%MERO-Deploy-App.ps1" goto missing
if not exist "%APP%MERO-Deploy-Studio.ps1" goto missing

rem Its own name each time, because a second copy cannot use the file while the first is open.
set "ERR=%TEMP%\MERO-Deploy-Studio-error-%RANDOM%.txt"
rem One line, because this file can be moved while Studio is open.
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%APP%MERO-Deploy-Studio.ps1" "%~1" 2>"%ERR%" && del "%ERR%" || start "" "%SystemRoot%\System32\notepad.exe" "%ERR%" & exit

:missing
echo.
echo   Some of the Studio files are missing from this folder.
echo.
echo   If you opened this from inside the zip, close it, right-click the zip,
echo   choose Extract All, and run it from the extracted folder.
echo   If you moved it, move the whole MERO-Deploy-Studio folder together.
echo   If your antivirus has just shown a warning, look in its quarantine.
echo.
pause
exit
