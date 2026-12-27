@echo off
rem find-gowin.cmd - set GOWIN_DIR (the folder that holds IDE and Programmer) unless it is already set.
if not defined GOWIN_DIR for /d %%D in ("C:\Gowin\Gowin_*") do set "GOWIN_DIR=%%~fD"
if not exist "%GOWIN_DIR%\IDE\bin\gw_sh.exe" (echo Gowin EDA not found: set GOWIN_DIR & exit /b 2)
exit /b 0
