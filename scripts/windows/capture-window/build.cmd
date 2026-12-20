@echo off
setlocal
for /f "usebackq tokens=*" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VS=%%i"
if not defined VS exit /b 1
call "%VS%\Common7\Tools\VsDevCmd.bat" -arch=x64 -host_arch=x64 -no_logo || exit /b 1
cd /d "%~dp0..\..\.."
if not exist .build\windows mkdir .build\windows
cl /nologo /std:c++20 /EHsc /permissive- /W4 /O2 /Fo.build\windows\capture.obj /Fe.build\windows\capture.exe scripts\windows\capture-window\capture.cpp windowsapp.lib d3d11.lib user32.lib
