@echo off
setlocal
if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
if "%~2"=="" exit /b 1
set "ARCH=%~1"
set "PLATFORM=ARM64"
if /i "%ARCH%"=="x64" set "PLATFORM=x64"
set "ION_TEST_DATA=%~f2"
if exist "%ION_TEST_DATA%" exit /b 1
set "EXE=%~dp0..\Ion.App\bin\%PLATFORM%\Release\net10.0-windows10.0.26100.0\win-%ARCH%\publish\Ion.App.exe"
start "" /wait "%EXE%" --u3-acceptance --data-dir "%ION_TEST_DATA%"
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'u3-acceptance' -and $_.data.passed})) {exit 1}"
exit /b %ERRORLEVEL%
