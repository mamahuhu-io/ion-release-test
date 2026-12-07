@echo off
setlocal
if defined DOTNET_ROOT set "PATH=%DOTNET_ROOT%;%PATH%"
where dotnet >nul 2>&1
if errorlevel 1 exit /b 1
set "DOTNET_CLI_TELEMETRY_OPTOUT=1"
set "DOTNET_NOLOGO=1"
set "RID=win-arm64"
set "ARCH=arm64"
set "PLATFORM=ARM64"
if /i "%~1"=="x64" (set "RID=win-x64")
if /i "%~1"=="x64" (set "ARCH=x64")
if /i "%~1"=="x64" (set "PLATFORM=x64")
if not "%~1"=="" if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
cd /d "%~dp0.."
powershell -NoProfile -Command "$drive=(Get-Item -LiteralPath .).PSDrive.Name; if ((Get-PSDrive -Name $drive).Free -lt 2GB) { Write-Host ('Insufficient build disk space: '+$drive); exit 1 }"
if errorlevel 1 exit /b 2
dotnet publish Ion.App\Ion.App.csproj -c Release -r %RID% -p:RuntimeIdentifier=%RID% -p:Platform=%PLATFORM% -p:IonArch=%ARCH% -p:RestoreLockedMode=true --nologo -v minimal
