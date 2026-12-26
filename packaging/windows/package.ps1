$Destination = "$PSScriptRoot/../../.build/windows"
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = (Resolve-Path "$PSScriptRoot/../..").Path
$out = (New-Item -ItemType Directory -Force $Destination).FullName
$version = (Get-Content "$root/VERSION" -Raw).Trim()
$base = "JiGuang-Negative-Lab-$version-Windows-x64"
$stage = "$out/stage"
$assets = "$out/assets"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
New-Item -ItemType Directory -Force "$stage/ui", $assets | Out-Null
Push-Location $root
try {
    $bin = swift build -c release --show-bin-path
    Copy-Item "$bin/JiGuangNegativeLabWindows.exe","$bin/jnl-core-cli.exe", "$bin/jnl-studio-cli.exe", "docs/windows.md",
              "Support/ThirdPartyNotices.md", "CHANGELOG.md" $stage
    # Distribute the exact corresponding source with every CDDL binary.
    Copy-Item "Vendor/LibRaw/LibRaw-0.22.3.tar.gz" $stage
    Copy-Item "$out/codecs/LibRaw-0.22.3/LICENSE.CDDL" "$stage/LibRaw-LICENSE.txt"
    Copy-Item "$out/codecs/LibRaw-0.22.3/COPYRIGHT" "$stage/LibRaw-COPYRIGHT.txt"
    Copy-Item "$out/codecs/Little-CMS-lcms2.18/LICENSE" "$stage/LittleCMS-LICENSE.txt"
    Copy-Item "$out/codecs/jpeg-9f/README" "$stage/IJG-README.txt"
    Copy-Item "$out/codecs/zlib-1.4/LICENSE" "$stage/zlib-LICENSE.txt"
    Copy-Item "Vendor/Monocypher/LICENCE.md" "$stage/Monocypher-LICENSE.md"
    Copy-Item "Vendor/Swift/*-LICENSE.txt" $stage
    Copy-Item "Vendor/WebView2/LICENSE.txt" "$stage/WebView2-LICENSE.txt"
    if (Test-Path ui/package.json) {
        if (!(Test-Path ui/dist/index.html)) { throw "Missing UI build" }
        Copy-Item ui/dist/* "$stage/ui" -Recurse -Force
    } elseif ($env:GITHUB_REF_TYPE -eq 'tag') {
        throw "Tagged builds require the complete UI"
    } else {
        Write-Warning "Host-only build. Smoke captures will show the WebView2 diagnostics page."
    }
    Copy-Item packaging/windows/jnl-bridge-test.html "$stage/ui"
    $runtime = (swiftc -print-target-info | ConvertFrom-Json).paths.runtimeLibraryPaths
    foreach ($path in $runtime) {
        # Swift 6.4 also lists the compiler bin directory. Do not bundle
        # SourceKit, LLDB, clang or build tools with an end-user install.
        if (Test-Path "$path/swiftCore.dll") { Copy-Item "$path/*.dll" $stage -Force }
    }
    if (!(Test-Path "$stage/swiftCore.dll")) { throw 'Missing Swift runtime' }
    $hashes = Get-ChildItem "$stage/*.dll" | Sort-Object Name | ForEach-Object {
        "$((Get-FileHash $_.FullName).Hash.ToLowerInvariant()) *$($_.Name)"
    }
    ($hashes -join "`n") + "`n" | Set-Content "$stage/Runtime.sha256" -Encoding ascii -NoNewline
    $env:JNL_INSTALL_VERSION = $version
    $env:JNL_BUILD_NUMBER = git rev-list --count HEAD
    $env:JNL_INSTALL_STAGE = $stage
    $env:JNL_INSTALL_OUT = $assets
    $exe = "$stage/JiGuangNegativeLabWindows.exe"
    if ((Get-Item $exe).VersionInfo.FileVersion -ne "$version.$env:JNL_BUILD_NUMBER") {
        throw 'Stale or missing resources. Re-run resources.ps1 and rebuild.'
    }

    $inno = "${env:ProgramFiles(x86)}\Inno Setup 6"
    if (!(Test-Path "$inno/ISCC.exe") -or
        (Get-FileHash "$inno/ISCC.exe").Hash -ne '8a430b74fd1ecef5651f514a62b5341b0c65e1a53ffe5ba33cc26cf57e67029f' -or
        (Get-FileHash "$inno/ISCmplr.dll").Hash -ne '2c230c3e99bc42215221b2c847356fbbe9eae33a15a842be429e94fd26e7c436') {
        $setup = "$out/innosetup-6.4.3.exe"
        if (!(Test-Path $setup)) {
            Invoke-WebRequest 'https://github.com/jrsoftware/issrc/releases/download/is-6_4_3/innosetup-6.4.3.exe' -OutFile $setup
        }
        if ((Get-FileHash $setup).Hash -ne 'f3c42116542c4cc57263c5ba6c4feabfc49fe771f2f98a79d2f7628b8762723b') {
            throw 'Inno Setup SHA-256 mismatch'
        }
        $inno = "$out/Inno"
        $compiler = Start-Process $setup -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',
            '/CURRENTUSER',"/DIR=`"$inno`"" -PassThru -Wait
        if ($compiler.ExitCode) { throw "Inno Setup installation failed ($($compiler.ExitCode))" }
    }
    $bootstrap = "$out/MicrosoftEdgeWebview2Setup.exe"
    if (!(Test-Path $bootstrap)) {
        Invoke-WebRequest 'https://msedge.sf.dl.delivery.mp.microsoft.com/filestreamingservice/files/4bc20d94-f9f6-4fe1-bc75-0d3a6987e74e/MicrosoftEdgeWebview2Setup.exe' -OutFile $bootstrap
    }
    if ((Get-FileHash $bootstrap).Hash -ne '8d44f412d5e751fa5b8c894c4454897f575a9be2872d6a50a50df41bf9639309') {
        throw 'WebView2 bootstrapper SHA-256 mismatch'
    }
    $env:JNL_BOOTSTRAP = $bootstrap
    # Share the import filter with per-user Open With. Never set the default handler.
    (Get-Content "$PSScriptRoot/import-extensions.txt" -Raw).Trim() -split '\s+' | ForEach-Object {
        $ext = ".$_"
        "Root: HKCU; Subkey: `"Software\Classes\$ext`"; Flags: uninsdeletekeyifempty"
        "Root: HKCU; Subkey: `"Software\Classes\$ext\OpenWithProgids`"; ValueType: string; ValueData: `"`"; ValueName: `"{#Product}`"; Flags: uninsdeletevalue uninsdeletekeyifempty"
        "Root: HKCU; Subkey: `"Software\Classes\Applications\{#Binary}\SupportedTypes`"; ValueType: string; ValueName: `"$ext`"; ValueData: `"`""
    } | Set-Content "$out/associations.iss" -Encoding ascii
    # Only JNL knows its own roll packages, so a double click opens them.
    "Root: HKCU; Subkey: `"Software\Classes\.jnlroll`"; ValueType: string; ValueData: `"{#Product}`"; Flags: uninsdeletevalue" |
        Add-Content "$out/associations.iss" -Encoding ascii
    & "$inno/ISCC.exe" /Qp "/I$out" "$PSScriptRoot/JNL.iss"
    $archive = "$assets/$base.zip"
    Compress-Archive "$stage/*" $archive -Force -CompressionLevel Fastest
    foreach ($file in $archive,"$assets/$base-Setup.exe") {
        $hash = (Get-FileHash $file).Hash.ToLowerInvariant()
        "$hash *$([IO.Path]::GetFileName($file))`n" | Set-Content "$file.sha256" -Encoding ascii -NoNewline
        Write-Host "$file SHA-256 $hash"
    }
} finally {
    Pop-Location
}
