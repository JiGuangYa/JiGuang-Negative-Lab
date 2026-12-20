# Run in the interactive test session after package.ps1, with a previous
# per-user installer. Never install over an existing JNL instance.
param([Parameter(Mandatory)][string] $Previous,
      [ValidateSet('install','quit')][string] $Action = 'install')
$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
foreach ($n in 'HTTP_PROXY','HTTPS_PROXY','NO_PROXY') { Set-Item "env:$n" ([Environment]::GetEnvironmentVariable($n,'User')) }
$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot/../.."
$case = 'JNL-' + [guid]::NewGuid().ToString('N')
$work = (New-Item -ItemType Directory "C:\jnl\tmp\e\$case").FullName
$env:TEMP = $env:TMP = $work
$env:JNL_DEFAULTS_SUITE = $case
foreach ($k in 'LIBRARY','PRESETS','FILM_STRIP_TEMPLATES','COLOR_LOOKS','EXPORT_QUEUE','EXPORT_DESTINATION') {
    Set-Item "env:JNL_${k}_PATH" "$work\$k"
}
$installed = "$work\app"
$app = "$installed\JiGuangNegativeLabWindows.exe"
$shortcut = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\JiGuang Negative Lab.lnk"
$uninstall = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\JiGuang.NegativeLab_is1'
$classes = 'HKCU:\Software\Classes'
$product = 'JiGuang.NegativeLab.Image'
$extensions = (Get-Content packaging/windows/import-extensions.txt -Raw).Trim() -split '\s+'
function Invoke-SetupAndWait($file, $options) {
    $p = Start-Process $file -ArgumentList $options -PassThru
    if (!$p.WaitForExit(120000) -or $p.ExitCode) { throw "Setup failed: $file $($p.ExitCode)" }
}
$lock = 'C:\jnl\gui.lock'
while ($true) {
    try { New-Item -ItemType Directory $lock | Out-Null; break }
    catch { if (!(Test-Path $lock)) { throw }; Start-Sleep -Seconds 10 }
}
try {
    foreach ($key in $uninstall,$shortcut,"$classes\$product","$classes\Applications\JiGuangNegativeLabWindows.exe") {
        if (Test-Path $key) { throw "Existing JNL registration $key" }
    }
    foreach ($ext in $extensions) {
        $key = "$classes\.$ext\OpenWithProgids"
        if ((Test-Path $key) -and (Get-Item $key).GetValueNames() -contains $product) { throw "Existing binding $ext" }
    }
    $bin = swift build -c release --show-bin-path
    $out = (Resolve-Path .build/windows).Path
    $env:JNL_INSTALL_OUT = $work
    $env:JNL_INSTALL_STAGE = "$out\stage"
    $env:JNL_INSTALL_VERSION = (Get-Content VERSION -Raw).Trim()
    $env:JNL_BUILD_NUMBER = git rev-list --count HEAD
    $env:JNL_BOOTSTRAP = "$out\MicrosoftEdgeWebview2Setup.exe"
    if ($Action -eq 'install') {
        $compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
        & $compiler /Q /DJNL_INSTALLATION_PROBE "/I$out" "$PWD\packaging\windows\JNL.iss"
        if ($LASTEXITCODE) { throw 'Probe build failed' }
        $setup = (Get-Item "$work\*Setup.exe")
        "$((Get-FileHash $setup.FullName).Hash.ToLowerInvariant()) *$($setup.Name)" |
            Set-Content "$($setup.FullName).sha256" -Encoding ascii
    } else {
        $setup = Get-Item "$out\assets\*Setup.exe"
    }
    Set-Content $env:JNL_LIBRARY_PATH 'retained catalog'
    $original = (Get-FileHash $env:JNL_LIBRARY_PATH).Hash
    $silent = @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/CURRENTUSER')
    try {
        Invoke-SetupAndWait $Previous ($silent + @("/DIR=$installed",'/LANG=zhHans'))
        $old = (Get-Item $app).VersionInfo.FilePrivatePart
        if ($old -ge [int]$env:JNL_BUILD_NUMBER) { throw 'Previous installer must be older' }
        if (!(Test-Path $shortcut)) { throw 'Missing Start shortcut' }
        Write-Host "Installed $old"
        # Keep the hidden diagnostic alive long enough to overlap the update.
        $page = "$installed\ui\jnl-bridge-test.html"
        $content = [IO.File]::ReadAllText($page).Replace("send('ui.ready')", "setTimeout(()=>send('ui.ready'),6000)")
        [IO.File]::WriteAllText($page, $content)
        $ErrorActionPreference = 'Continue'
        node Tests/WindowsServices/loopback.mjs $setup.FullName "$bin\jnl-update-check.exe" $app $old $work $Action
        $ErrorActionPreference = 'Stop'
        if ($LASTEXITCODE) { Start-Sleep -Seconds 20; throw 'Update failed' }
        $until = (Get-Date).AddSeconds(120)
        while ($true) {
            if ($Action -eq 'install') {
                if (Test-Path "$installed\relaunch.txt") { break }
            } elseif ((Test-Path $app) -and (Get-Item $app).VersionInfo.FilePrivatePart -eq [int]$env:JNL_BUILD_NUMBER) {
                # The outer Inno process waits for its extracted child.
                $running = Get-Process -Name 'Setup-*' -ErrorAction SilentlyContinue |
                    Where-Object { $_.Path -and $_.Path.StartsWith("$work\stage\") }
                if (!$running) { break }
            }
            if ((Get-Date) -gt $until) { throw 'Upgrade/relaunch timeout' }
            Start-Sleep -Milliseconds 500
        }
        Start-Sleep -Seconds 2
        $unexpected = Get-Process -Name JiGuangNegativeLabWindows -ErrorAction SilentlyContinue |
            Where-Object { $_.Path -eq $app }
        if ($unexpected) { $unexpected | Stop-Process; throw 'Unexpected running instance after upgrade' }
        if ((Get-Item $app).VersionInfo.FilePrivatePart -ne [int]$env:JNL_BUILD_NUMBER) { throw 'Build mismatch' }
        foreach ($ext in $extensions) {
            if ((Get-Item "$classes\.$ext\OpenWithProgids").GetValueNames() -notcontains $product) { throw "Missing $ext" }
        }
        Write-Host "Upgraded to $env:JNL_BUILD_NUMBER ($Action), checked $($extensions.Count) extensions"
        $p = Start-Process $app -ArgumentList '--self-test' -PassThru
        if (!$p.WaitForExit(60000) -or $p.ExitCode) { throw 'Upgraded app self-test failed' }
        # Exercise the exact shipping installer as well as the restart probe.
        Invoke-SetupAndWait (Get-Item "$out\assets\*Setup.exe").FullName ($silent + @('/LANG=english'))
    } finally {
        if (Test-Path "$installed\unins000.exe") {
            Invoke-SetupAndWait "$installed\unins000.exe" @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART')
        }
    }
    if ((Test-Path $app) -or (Test-Path $shortcut) -or (Test-Path $uninstall) -or
        (Test-Path "$classes\$product") -or ((Get-FileHash $env:JNL_LIBRARY_PATH).Hash -ne $original)) {
        throw 'Uninstall or catalog retention failed'
    }
    foreach ($ext in $extensions) {
        $key = "$classes\.$ext\OpenWithProgids"
        if ((Test-Path $key) -and (Get-Item $key).GetValueNames() -contains $product) { throw "Orphaned binding $ext" }
    }
    Write-Host 'PASS uninstall, registry cleanup, original catalog retained'
} catch {
    Write-Host "FAILED: $_ $($_.ScriptStackTrace)"
    throw
} finally {
    Remove-Item -LiteralPath $lock
    if (!(Test-Path "$installed\unins000.exe")) { Remove-Item $work -Recurse -Force }
}
