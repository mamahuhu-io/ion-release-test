@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
set "ARCH=%~1"
if /i not "%ARCH%"=="arm64" if /i not "%ARCH%"=="x64" exit /b 1
if "%~2"=="" exit /b 1
if "%~3"=="" exit /b 1
set "FIXTURE=%~f2"
set "OUTPUT=%~f3"
cd /d "%~dp0.."
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r win-%ARCH% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -o "artifacts\%ARCH%\vault-tests"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\vault-tests\Ion.Tests.exe" --vault-only "%FIXTURE%" "%OUTPUT%"
exit /b %ERRORLEVEL%
