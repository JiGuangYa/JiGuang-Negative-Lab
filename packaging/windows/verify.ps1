# Runs only on an ephemeral CI machine. Exercise the extracted and installed
# bytes with no Swift toolchain / developer tools on the child search path.
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'Installation test requires a disposable GitHub-hosted runner'
}
$folder = "$PSScriptRoot/../../.build/windows/assets"
$portable = "$env:RUNNER_TEMP/JNL portable"
$shots = "$env:RUNNER_TEMP/screenshots"
$installed = "$env:LOCALAPPDATA/Programs/JiGuang Negative Lab"
$command = 'HKCU:\Software\Classes\JiGuang.NegativeLab.Image\shell\open\command'
$openWith = 'HKCU:\Software\Classes\.nef\OpenWithProgids'
$executable = 'JiGuangNegativeLabWindows.exe'
New-Item -ItemType Directory -Force $shots | Out-Null
Expand-Archive "$folder/*.zip" $portable
function Test-HostPackage($path, [switch]$Capture) {
    $savedPath = $env:PATH
    try {
        $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
        $arguments = if ($Capture) { @('--smoke-screenshot', $shots) } else { @('--self-test') }
        $report = & "$path/$executable" @arguments | Out-String
        $status = $LASTEXITCODE
        Write-Host $report
        if ($status -ne 0 -or !$report -or ($report | ConvertFrom-Json).status -ne 'pass') {
            throw "Application failed ($status) $arguments"
        }
    } finally { $env:PATH = $savedPath }
}
Test-HostPackage $portable
Test-HostPackage $portable -Capture
foreach ($scale in 100,150) {
    foreach ($name in 'window','webview') {
        $path = "$shots/$name-$scale.png"
        $picture = [System.Drawing.Image]::FromFile($path)
        try {
            Write-Host "$name $scale% $($picture.Width) x $($picture.Height)"
            if ($name -eq 'window' -and ($picture.Width -ne 1600 -or $picture.Height -ne 1000)) {
                throw 'Unexpected window dimensions'
            }
            if ((Get-Item $path).Length -lt 12000) { throw "Empty capture $path" }
        } finally { $picture.Dispose() }
    }
}
$installer = (Get-Item "$folder/*-Setup.exe").FullName
function Invoke-SetupTest($file) {
    $process = Start-Process $file -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART' -Wait -PassThru
    if ($process.ExitCode) { throw "Setup failed ($($process.ExitCode))" }
}
Invoke-SetupTest $installer
Invoke-SetupTest $installer
if (!(Test-Path "$installed/$executable") -or !(Test-Path $command) -or
    !((Get-Item $openWith).GetValueNames() -contains 'JiGuang.NegativeLab.Image') -or
    !(Test-Path "$env:APPDATA/Microsoft/Windows/Start Menu/Programs/JiGuang Negative Lab.lnk")) {
    throw 'Per-user upgrade or registration failed'
}
Test-HostPackage $installed
Invoke-SetupTest "$installed/unins000.exe"
if ((Test-Path "$installed/$executable") -or (Test-Path $command)) { throw 'Uninstall failed' }
