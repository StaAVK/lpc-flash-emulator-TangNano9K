@echo off
rem build.cmd top : build a design; the result is fpga\build\top\impl\pnr\top.fs. Exit code 0 = success.
setlocal
if "%~1"=="" (echo usage: build.cmd top & exit /b 2)
call "%~dp0find-gowin.cmd" || exit /b 2
set "FS=%~dp0..\build\%~1\impl\pnr\%~1.fs"
rem Gowin EDA makes the file read-only: without /f the old one would stay and look like a success
if exist "%FS%" del /f "%FS%"
"%GOWIN_DIR%\IDE\bin\gw_sh.exe" "%~dp0build.tcl" %~1
if not exist "%FS%" (echo BUILD FAILED & exit /b 1)
exit /b 0
