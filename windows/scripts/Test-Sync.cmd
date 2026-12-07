@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
set "ARCH=%~1"
if /i not "%ARCH%"=="arm64" if /i not "%ARCH%"=="x64" exit /b 1
if "%~2"=="" exit /b 1
if "%~3"=="" exit /b 1
if "%~4"=="" exit /b 1
set "FIXTURE=%~f2"
set "OUTPUT=%~f3"
set "PORT=%~4"
cd /d "%~dp0.."
dotnet publish Ion.Tests\Ion.Tests.csproj -c Release -r win-%ARCH% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal -m:1 -nr:false -o "artifacts\%ARCH%\w5-tests"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\w5-tests\Ion.Tests.exe" --w5-models "%FIXTURE%"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\w5-tests\Ion.Tests.exe" --w5-network "%PORT%"
if errorlevel 1 exit /b 1
rem Network and workflow checks use separate fixture roots except the intentional
rem drop-after-save mode. Reset only the dedicated in-memory test fixture first.
"artifacts\%ARCH%\w5-tests\Ion.Tests.exe" --w5-reset "%PORT%"
if errorlevel 1 exit /b 1
"artifacts\%ARCH%\w5-tests\Ion.Tests.exe" --w5-workflow "%PORT%" "%OUTPUT%"
exit /b %ERRORLEVEL%
