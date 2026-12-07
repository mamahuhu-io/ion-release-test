@echo off
setlocal
if /i not "%~1"=="arm64" if /i not "%~1"=="x64" exit /b 1
if "%~2"=="" exit /b 1
set "ARCH=%~1"
set "DATA=%~f2"
rem Public disposable loopback fixture only. Must use a new data directory.
call "%~dp0Test-SFTPFinal.cmd" %ARCH% "%DATA%"
if errorlevel 1 exit /b 1
set "EXE=%~dp0..\artifacts\%ARCH%\vault-tests\Ion.Tests.exe"
"%EXE%" --w4-sftp
if errorlevel 1 exit /b 1
"%EXE%" --w4-batch "%DATA%\batch"
if errorlevel 1 exit /b 1
"%EXE%" --w4-transfer "%DATA%\transfer"
if errorlevel 1 exit /b 1
echo PASS W4 full integration %ARCH%
exit /b 0
