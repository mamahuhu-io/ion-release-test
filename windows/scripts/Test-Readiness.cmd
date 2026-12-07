@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
set "ARCH=%~1"
if /i not "%ARCH%"=="arm64" if /i not "%ARCH%"=="x64" exit /b 1
if "%~2"=="" (
 echo Usage: Test-Readiness.cmd arm64 C:\absolute\fresh-results [soak-minutes]
 exit /b 1
)
set "RESULT=%~f2"
if exist "%RESULT%" (
 echo Use a fresh isolated result directory.
 exit /b 1
)
set "PLATFORM=ARM64"
if /i "%ARCH%"=="x64" set "PLATFORM=x64"
cd /d "%~dp0.."
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r win-%ARCH% -p:Platform=%PLATFORM% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -m:1 -nr:false -o "artifacts\%ARCH%\readiness-tests"
if errorlevel 1 exit /b 1
set "EXE=%CD%\artifacts\%ARCH%\readiness-tests\Ion.Tests.exe"
set "CORE=%CD%\artifacts\%ARCH%\readiness-tests\ion-windows-core.dll"
mkdir "%RESULT%"
"%EXE%" --w6-diagnostics "%RESULT%\diagnostic-sample" > "%RESULT%\diagnostics.log" 2>&1
if errorlevel 1 exit /b 1
"%EXE%" "%CORE%" > "%RESULT%\terminal.log" 2>&1
if errorlevel 1 exit /b 1
if not "%~3"=="" (
 "%EXE%" --w6-soak "%CORE%" "%~3" "%RESULT%\soak.json" > "%RESULT%\soak.log" 2>&1
 if errorlevel 1 exit /b 1
)
echo PASS readiness %ARCH% - results: %RESULT%
exit /b 0
