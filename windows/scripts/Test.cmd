@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
set "RID=win-arm64"
set "ARCH=arm64"
set "PLATFORM=ARM64"
if /i "%~1"=="x64" (set "RID=win-x64")
if /i "%~1"=="x64" (set "ARCH=x64")
if /i "%~1"=="x64" (set "PLATFORM=x64")
if not "%~1"=="" if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
cd /d "%~dp0.."
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r %RID% -p:RuntimeIdentifier=%RID% -p:Platform=%PLATFORM% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -o "artifacts\%ARCH%\local-tests"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\local-tests\Ion.Tests.exe" "%CD%\artifacts\%ARCH%\bin\ion-windows-core.dll"
exit /b %ERRORLEVEL%
