@echo off
REM Build tcpser with the local Cygwin toolchain (gcc + make in D:\cygwin64).
REM Double-click this file, or run it from a normal cmd window.

set "PATH=D:\cygwin64\bin;%PATH%"
cd /d "D:\Commodore\tcpser\tcpser"

REM IMPORTANT: a cygwin1.dll sitting in this folder gets loaded by cc1.exe
REM (Windows searches the current dir before PATH). If it isn't the EXACT
REM toolchain version, Cygwin derives the wrong root, can't find headers, and
REM cc1 hangs forever reading stdin. So move it aside during the build.
if exist cygwin1.dll move /y cygwin1.dll cygwin1.dll.buildhide >nul

echo === Cleaning ===
make clean

echo === Building ===
make

echo === Installing matching runtime cygwin1.dll next to tcpser.exe ===
copy /y "D:\cygwin64\bin\cygwin1.dll" cygwin1.dll >nul
if exist cygwin1.dll.buildhide del cygwin1.dll.buildhide >nul

echo.
if exist tcpser.exe (
  echo BUILD OK: tcpser.exe
  dir tcpser.exe
) else (
  echo BUILD FAILED - see messages above
)

echo.
pause
