$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    $version = (Get-Content ../../VERSION -Raw).Trim()
    $build = git rev-list --count HEAD
    if ($version -notmatch '^\d+\.\d+\.\d+$' -or !$build -or (git rev-parse --is-shallow-repository) -ne 'false') {
        throw "Need a semantic VERSION and full Git history for VERSIONINFO"
    }
    $out = (New-Item ../../.build/windows -ItemType Directory -Force).FullName
    $extensions = (Get-Content import-extensions.txt -Raw).Trim() -split '\s+'
    if ($extensions -notmatch '^[a-z0-9]+$') { throw "Invalid import extension" }
    $filter = ($extensions | ForEach-Object { "*.$_" }) -join ';'
    @"
#define JNL_IMPORT_FILTER "$filter"
#define JNL_VERSION "$version"
#define JNL_FILE_VERSION "$version.$build"
#define JNL_NUMBERS $($version.Replace('.', ',')),$build
"@ | Set-Content "$out/version.h" -Encoding ascii
    # Compile just the native dialog keys from the shared string tables.
    $keys = Get-Content -Encoding utf8 ../../Sources/CJNLWindowsShell/Text.h | ForEach-Object {
        if ($_ -match '^#define IDS_(\w+) ') { $Matches[1] }
    }
    $languages = [ordered]@{
        en = '9, 1'
        'zh-Hans' = '4, 2'
        'zh-Hant' = '4, 1'
        ja = '17, 1'
    }
    $strings = foreach ($language in $languages.Keys) {
        "LANGUAGE $($languages[$language])"
        'STRINGTABLE'
        'BEGIN'
        $translations = @{}
        foreach ($line in Get-Content -Encoding utf8 "../../Support/Localization/$language.lproj/Localizable.strings") {
            if ($line -match '^"windows\.shell\.(\w+)"\s*=\s*(".*");$') {
                $translations[$Matches[1]] = $Matches[2]
            }
        }
        foreach ($key in $keys) {
            if (!$translations[$key]) { throw "Missing $language translation for windows.shell.$key" }
            "IDS_$key $($translations[$key])"
        }
        'END'
    }
    $strings | Set-Content "$out/localized.rc" -Encoding utf8
    $rc = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\rc.exe" |
        Sort-Object FullName | Select-Object -Last 1
    & $rc.FullName /nologo /c 65001 /i $out /fo "$out/JNL.res" JNL.rc
    if ($LASTEXITCODE) { throw "Resource compilation failed" }
} finally {
    Pop-Location
}

# Swift Build 6.4 treats the resource as a linker flag, not a dependency.
# Invalidate only the generated host so incremental builds pick up VERSIONINFO.
foreach ($configuration in 'debug','release') {
    $bin = swift build -c $configuration --show-bin-path
    if ($LASTEXITCODE) { throw 'Cannot locate Swift products' }
    $app = Join-Path $bin 'JiGuangNegativeLabWindows.exe'
    if ((Test-Path $app) -and (Get-Item $app).VersionInfo.FileVersion -ne "$version.$build") {
        Remove-Item -LiteralPath $app
    }
}
