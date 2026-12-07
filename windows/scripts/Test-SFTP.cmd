@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
set "ARCH=%~1"
cd /d "%~dp0.."
rem Requires the isolated loopback W4 fixture on ports 22324/22325.
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r win-%ARCH% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -o "artifacts\%ARCH%\vault-tests"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\vault-tests\Ion.Tests.exe" --w4-sftp
exit /b %ERRORLEVEL%
