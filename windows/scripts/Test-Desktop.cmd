@echo off
setlocal
set "RID=win-arm64"
set "PLATFORM=ARM64"
if /i "%~1"=="x64" (set "RID=win-x64")
if /i "%~1"=="x64" (set "PLATFORM=x64")
if not "%~1"=="" if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
if "%~2"=="" (
 echo Usage: Test-Desktop.cmd arm64 C:\absolute\new-test-directory
 exit /b 1
)
set "ION_TEST_DATA=%~f2"
if exist "%ION_TEST_DATA%\settings.json" (
 echo Use a new isolated test directory.
 exit /b 1
)
set "EXE=%~dp0..\Ion.App\bin\%PLATFORM%\Release\net10.0-windows10.0.26100.0\%RID%\publish\Ion.App.exe"
if not exist "%EXE%" exit /b 1
start "" /wait "%EXE%" --w2-acceptance --data-dir "%ION_TEST_DATA%"
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'w2-acceptance' -and $_.data.phase -eq 'save' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'u2-acceptance' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'u4-acceptance' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'u5c-acceptance' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'tab-switch-acceptance' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'title-acceptance' -and $_.data.passed})) {exit 1}"
if errorlevel 1 exit /b 1
start "" /wait "%EXE%" --w2-acceptance --w2-restore-check --data-dir "%ION_TEST_DATA%"
powershell -NoProfile -Command "$events=Get-ChildItem -LiteralPath ($env:ION_TEST_DATA+'\logs') -Filter 'app-*.jsonl' | Get-Content | ConvertFrom-Json; if (-not ($events | Where-Object {$_.kind -eq 'w2-acceptance' -and $_.data.phase -eq 'restart' -and $_.data.passed})) {exit 1}"
exit /b %ERRORLEVEL%
