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
$avif = "$root/Vendor/AVIF/libavif-1.2.1.tar.gz"
$aom = "$root/Vendor/AVIF/libaom-3.9.1.tar.gz"
if ((Get-FileHash $avif).Hash -ne '9c859c7c12ccb0f407511bfe303e6a7247f5f6738f54852662c6df8048daddf4' -or
    (Get-FileHash $aom).Hash -ne '1e86d8a5ab7b901e94bab535808964ad430bb4b3b916e2a1c49a3afabfa22dfd') {
    throw 'Unexpected AVIF source checksum'
}
if (!(Test-Path "$out/libavif-1.2.1/CMakeLists.txt")) {
    tar.exe -xzf $avif -C $out
    if ($LASTEXITCODE) { throw 'Cannot extract libavif' }
}
if (!(Test-Path "$out/libavif-1.2.1/ext/aom/CMakeLists.txt")) {
    $aomStage = "$out/aom-3.9.1-source"
    New-Item -ItemType Directory -Force $aomStage | Out-Null
    tar.exe -xzf $aom -C $aomStage
    if ($LASTEXITCODE) { throw 'Cannot extract libaom' }
    New-Item -ItemType Directory -Force "$out/libavif-1.2.1/ext/aom" | Out-Null
    Copy-Item "$aomStage/*" "$out/libavif-1.2.1/ext/aom" -Recurse -Force
}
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

    # libavif is built with its local, pinned libaom source and merged as one
    # static archive. No WIC Store codec or DLL is loaded by the application.
    $avifBuild = "$out/libavif-1.2.1/build"
    # Hosted Windows images may carry VS 18 (2026) while the laptop uses VS 17.
    # Select an installed CMake generator instead of assuming one year.
    $cmakeHelp = (cmake.exe --help | Out-String)
    $vsVersion = (& "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationVersion).Trim()
    $vsMajor = if ($vsVersion -match '^(\d+)') { [int]$Matches[1] } else { 0 }
    $generator = if ($vsMajor -ge 18 -and $cmakeHelp -match 'Visual Studio 18 2026') { 'Visual Studio 18 2026' }
                 elseif ($cmakeHelp -match 'Visual Studio 17 2022') { 'Visual Studio 17 2022' }
                 else { throw "No supported Visual Studio CMake generator found for $vsVersion" }
    $perlCommand = Get-Command perl.exe -ErrorAction SilentlyContinue
    if (!$perlCommand) {
        $gitCommand = Get-Command git.exe -ErrorAction SilentlyContinue
        if ($gitCommand) {
            $gitUsrPerl = Join-Path (Split-Path (Split-Path $gitCommand.Source -Parent) -Parent) 'usr/bin/perl.exe'
            if (Test-Path $gitUsrPerl) { $perlCommand = Get-Item $gitUsrPerl }
        }
    }
    if (!$perlCommand) { throw 'Perl is required for libaom. Install Git for Windows or put perl.exe on PATH.' }
    $perlPath = if ($perlCommand.Path) { $perlCommand.Path } else { $perlCommand.FullName }
    $nasmCommand = Get-Command nasm.exe -ErrorAction SilentlyContinue
    if (!$nasmCommand) { throw 'NASM is required for libaom. Install NASM and put nasm.exe on PATH.' }
    $nasmPath = if ($nasmCommand.Path) { $nasmCommand.Path } else { $nasmCommand.FullName }
    $cache = Join-Path $avifBuild 'CMakeCache.txt'
    if (Test-Path $cache) {
        $cachedGenerator = (Select-String -Path $cache -Pattern '^CMAKE_GENERATOR:INTERNAL=' | Select-Object -First 1).Line
        if ($cachedGenerator -and $cachedGenerator -notlike "*$generator*") {
            Remove-Item -LiteralPath $avifBuild -Recurse -Force
        }
    }
    cmake.exe -S "$out/libavif-1.2.1" -B $avifBuild -G $generator -A x64 `
        "-DPERL_EXECUTABLE=$perlPath" "-DCMAKE_ASM_NASM_COMPILER=$nasmPath" `
        -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DAVIF_BUILD_APPS=OFF `
        -DAVIF_BUILD_TESTS=OFF -DAVIF_BUILD_GDK_PIXBUF=OFF -DAVIF_CODEC_AOM=LOCAL `
        -DAVIF_CODEC_AOM_ENCODE=ON -DAVIF_CODEC_AOM_DECODE=OFF -DAVIF_LIBYUV=OFF `
        -DCONFIG_AV1_ENCODER=1 -DCONFIG_AV1_DECODER=0 -DENABLE_DOCS=OFF `
        -DENABLE_EXAMPLES=OFF -DENABLE_TESTDATA=OFF -DENABLE_TESTS=OFF -DENABLE_TOOLS=OFF
    if ($LASTEXITCODE) { throw 'libavif configure failed' }
    cmake.exe --build $avifBuild --config Release --target avif_static --parallel 4
    if ($LASTEXITCODE) { throw 'libavif build failed' }
    $avifLibrary = Get-ChildItem $avifBuild -Recurse -Filter 'avif.lib' |
        Where-Object { $_.FullName -match 'Release' } | Select-Object -First 1
    if (!$avifLibrary) { throw 'libavif static library missing' }
    Copy-Item $avifLibrary.FullName "$out/libavif-1.2.1/libavif.lib" -Force
} finally { Pop-Location }
