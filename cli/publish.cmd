@echo off
rem Builds the exe for users: one file that needs no .NET on the PC. Needs the .NET SDK 10 or later.
dotnet publish "%~dp0lpcflashemu" -c Release -r win-x64 -o "%~dp0publish" || exit /b 1
echo Ready: %~dp0publish\lpcflashemu.exe
