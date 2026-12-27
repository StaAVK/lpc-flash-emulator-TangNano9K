@echo off
rem program.cmd [--flash] file.fs : load a design into the FPGA over USB. Exit code 0 = success.
rem Without --flash it is lost at power-off and the flash is not touched. With --flash it is written to the flash inside
rem the FPGA, in place of the design that was there, checked, and from then on starts by itself at power-on.
setlocal
set "FLASH="
if /i "%~1"=="--flash" (set "FLASH=1" & shift /1)
if not exist "%~1" (echo usage: program.cmd [--flash] file.fs & exit /b 2)
call "%~dp0find-gowin.cmd" || exit /b 2
set "FS=%~f1"
set "LOG=%TEMP%\lpcflashemu-program-%RANDOM%.txt"
rem The programmer looks for its data files relative to its own folder.
cd /d "%GOWIN_DIR%\Programmer\bin"
if defined FLASH goto flash

call :run 2 --fsFile "%FS%" || goto failed
goto done

:flash
echo Writing to the flash, about 15 seconds. Do not disconnect the board.
call :run 5 --fsFile "%FS%" || goto failed
rem The programmer's own verification fails on this board even when the flash is right. Instead, clear the FPGA and let
rem it start from the flash: it checks the CRC of the design itself. Bit 13 of the status tells that it has started, the
rem user code tells which design it is.
call :run 24 || goto failed
call :run 1 || goto failed
ping -n 2 127.0.0.1 >nul
call :run 0 || goto failed
set "STARTED=0"
set "WANT=0"
set "GOT=-1"
for /f "tokens=2 delims=:" %%A in ('findstr /c:"Status Code" "%LOG%"') do set /a "STARTED=%%A & 0x2000"
for /f "tokens=2 delims=:" %%A in ('findstr /c:"User Code" "%LOG%"') do set /a "GOT=%%A"
for /f "tokens=2 delims=:" %%A in ('findstr /b /c:"//UserCode" "%FS%"') do set /a "WANT=%%A"
if "%STARTED%"=="0" (echo The FPGA does not start from the flash. & goto failed)
if not "%GOT%"=="%WANT%" (echo The FPGA has started another design from the flash. & goto failed)

:done
del "%LOG%"
echo Done.
exit /b 0

:failed
type "%LOG%"
del "%LOG%"
echo PROGRAMMING FAILED
exit /b 1

rem :run operation [options] : the exit code of the programmer is 0 even after an error, so look at what it says.
:run
"%GOWIN_DIR%\Programmer\bin\programmer_cli.exe" --device GW1NR-9C --run %* > "%LOG%" 2>&1
findstr /i /c:"error" /c:"failed" "%LOG%" >nul && exit /b 1
findstr /c:"Finished" "%LOG%" >nul || exit /b 1
exit /b 0
