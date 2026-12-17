@echo off
setlocal enabledelayedexpansion

REM Builds a self-contained Windows portable Release folder containing control.exe
REM and keeps .portable enabled so runtime logs write to debug_log.txt in this folder.

cd /d "%~dp0\..\..\.."
echo [Control] Building Windows release executable...
call flutter build windows --release
if errorlevel 1 (
  echo [Control] ERROR: flutter build windows --release failed.
  echo [Control] Ensure Flutter for Windows and Visual Studio "Desktop development with C++" are installed.
  exit /b 1
)

set "OUT_DIR=%~dp0"
set "REL_DIR=%CD%\build\windows\x64\runner\Release"

if not exist "%REL_DIR%\control.exe" (
  echo [Control] ERROR: Missing "%REL_DIR%\control.exe".
  exit /b 1
)

echo [Control] Copying portable files into "%OUT_DIR%"...
xcopy /E /I /Y "%REL_DIR%\*" "%OUT_DIR%" >nul
if not exist "%OUT_DIR%\.portable" (
  echo portable-mode=true> "%OUT_DIR%\.portable"
)

echo [Control] Windows portable bundle ready in "%OUT_DIR%":
dir /b "%OUT_DIR%"
echo [Control] Run control.exe; all runtime debug logs will write to "%OUT_DIR%debug_log.txt".
endlocal
