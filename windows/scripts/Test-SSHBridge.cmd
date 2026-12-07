@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
set "ARCH=arm64"
set "PLATFORM=ARM64"
if /i "%~1"=="x64" (set "ARCH=x64")
if /i "%~1"=="x64" (set "PLATFORM=x64")
if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 2
if "%~2"=="" exit /b 2
if "%~3"=="" exit /b 2
if "%~4"=="" exit /b 2
cd /d "%~dp0.."
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r win-%ARCH% -p:RuntimeIdentifier=win-%ARCH% -p:Platform=%PLATFORM% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -o "artifacts\%ARCH%\bridge-tests"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\bridge-tests\Ion.Tests.exe" --ssh-bridge "%~2" "%~3" "%~4"
exit /b %ERRORLEVEL%
