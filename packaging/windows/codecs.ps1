# Build unmodified CDDL LibRaw and MIT Little CMS with the x64 CRT used by Swift.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$out = (New-Item -Force -ItemType Directory "$root/.build/windows/codecs").FullName
$raw = "$root/Vendor/LibRaw/LibRaw-0.22.3.tar.gz"
$cms = "$out/lcms2.18.tar.gz"
if (!(Test-Path $cms)) {
    curl.exe --fail --location --retry 3 https://codeload.github.com/mm2/Little-CMS/tar.gz/refs/tags/lcms2.18 -o $cms
}
if ((Get-FileHash $raw).Hash -ne '789f3c33466210a1a0907f747a97c715d21bbf4af712f257fcbbd90111b227e4' -or
    (Get-FileHash $cms).Hash -ne '4f52a4459a93ac02b88e49b04dc0679e52fc92d36d3b722e5a1a44dbe8118236') {
    throw 'Unexpected codec source checksum'
}
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Install the Visual Studio x64 C++ build tools' }
Push-Location $out
try {
    tar.exe -xzf $raw
    tar.exe -xzf $cms
    @"
@echo off
call "$vs\VC\Auxiliary\Build\vcvars64.bat" || exit /b 1
cd LibRaw-0.22.3
nmake /s /f Makefile.msvc lib\libraw_static.lib || exit /b 1
cd ..\Little-CMS-lcms2.18
cl /nologo /c /O2 /MD /MP4 /Iinclude src\*.c || exit /b 1
lib /nologo /out:lcms2.lib *.obj || exit /b 1
"@ | Set-Content build.cmd -Encoding ascii
    & .\build.cmd
    if ($LASTEXITCODE) { throw 'Codec build failed' }
} finally { Pop-Location }
