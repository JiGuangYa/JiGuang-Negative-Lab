# Build unmodified CDDL LibRaw (including JPEG and Deflate DNG support)
# and MIT Little CMS with the x64 CRT used by Swift.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$out = (New-Item -Force -ItemType Directory "$root/.build/windows/codecs").FullName
$raw = "$root/Vendor/LibRaw/LibRaw-0.22.3.tar.gz"
# The checksum decides, not the server. A site that answers a build machine
# with a web page is skipped for the next mirror.
function Get-CodecSource($name, $urls, $sha256) {
    $file = "$out/$name.tar.gz"
    if (!(Test-Path $file)) {
        $PSNativeCommandUseErrorActionPreference = $false
        foreach ($url in $urls) {
            curl.exe --fail --location --retry 3 $url -o "$file.part"
            if (!$LASTEXITCODE -and (Get-FileHash "$file.part").Hash -eq $sha256) {
                Move-Item -Force "$file.part" $file
                break
            }
            Write-Warning "Invalid download for $name from $url"
        }
        if (!(Test-Path $file)) { throw "Invalid download for $name" }
    }
    if ((Get-FileHash $file).Hash -ne $sha256) { throw "Unexpected $name source checksum" }
    tar.exe -xzf $file -C $out
    if ($LASTEXITCODE) { throw "Cannot extract $name" }
}
if ((Get-FileHash $raw).Hash -ne '789f3c33466210a1a0907f747a97c715d21bbf4af712f257fcbbd90111b227e4') {
    throw 'Unexpected LibRaw source checksum'
}
Get-CodecSource 'lcms2.18' 'https://codeload.github.com/mm2/Little-CMS/tar.gz/refs/tags/lcms2.18' '4f52a4459a93ac02b88e49b04dc0679e52fc92d36d3b722e5a1a44dbe8118236'
Get-CodecSource 'jpegsrc.v9f' @('https://www.ijg.org/files/jpegsrc.v9f.tar.gz', 'https://deb.debian.org/debian/pool/main/libj/libjpeg9/libjpeg9_9f.orig.tar.gz') '04705c110cb2469caa79fb71fba3d7bf834914706e9641a4589485c1f832565b'
Get-CodecSource 'zlib-1.4' @('https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz', 'https://zlib.net/fossils/zlib-1.4.tar.gz') '02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584'
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Install the Visual Studio x64 C++ build tools' }
Push-Location $out
try {
    tar.exe -xzf $raw
    if ($LASTEXITCODE) { throw 'Cannot extract LibRaw' }
    # Use IJG's own list of library translation units. Its old makefile
    # includes win32.mak, removed from modern Windows SDKs.
    $make = (Get-Content jpeg-9f/makefile.vc -Raw) -replace '\\\r?\n',' '
    $sources = [regex]::Match($make, '(?m)^LIBSOURCES= (.+)$').Groups[1].Value.Trim()
    if (!$sources.StartsWith('jaricom.c ')) { throw 'Malformed IJG makefile' }
    @"
@echo off
call "$vs\VC\Auxiliary\Build\vcvars64.bat" || exit /b 1
cd jpeg-9f
copy /y jconfig.vc jconfig.h || exit /b 1
cl /nologo /c /O2 /MD /MP4 /I. $sources jmemnobs.c || exit /b 1
lib /nologo /out:jpeg.lib *.obj || exit /b 1
cd ..\zlib-1.4
cl /nologo /c /O2 /MD /MP4 /I. adler32.c crc32.c inflate.c inftrees.c inffast.c uncompr.c zutil.c || exit /b 1
lib /nologo /out:zlib.lib *.obj || exit /b 1
cd ..\LibRaw-0.22.3
nmake /s /a /f Makefile.msvc "JPEG_DEF=/DUSE_JPEG /I..\jpeg-9f /DUSE_ZLIB /I..\zlib-1.4" lib\libraw_static.lib || exit /b 1
cd ..\Little-CMS-lcms2.18
cl /nologo /c /O2 /MD /MP4 /Iinclude src\*.c || exit /b 1
lib /nologo /out:lcms2.lib *.obj || exit /b 1
"@ | Set-Content build.cmd -Encoding ascii
    & .\build.cmd
    if ($LASTEXITCODE) { throw 'Codec build failed' }
} finally { Pop-Location }
