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
    $rc = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\rc.exe" |
        Sort-Object FullName | Select-Object -Last 1
    & $rc.FullName /nologo /i $out /fo "$out/JNL.res" JNL.rc
    if ($LASTEXITCODE) { throw "Resource compilation failed" }
} finally {
    Pop-Location
}
