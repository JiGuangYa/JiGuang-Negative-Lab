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
$rollExtension = 'HKCU:\Software\Classes\.jnlroll'
$rollOpenWith = "$rollExtension\OpenWithProgids"
$executable = 'JiGuangNegativeLabWindows.exe'
New-Item -ItemType Directory -Force $shots | Out-Null
Expand-Archive "$folder/*.zip" $portable
function Test-HostPackage($path, [switch]$Capture) {
    if (!$Capture) {
        $cli = [Diagnostics.ProcessStartInfo]::new("$path/jnl.exe")
        $cli.UseShellExecute = $false
        $cli.RedirectStandardOutput = $true
        $cli.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
        $cli.ArgumentList.Add('--version')
        $version = (Get-Content "$PSScriptRoot/../../VERSION" -Raw).Trim()
        $probe = [Diagnostics.Process]::Start($cli)
        if (!$probe.WaitForExit(30000)) { $probe.Kill($true); throw 'jnl --version timed out' }
        if ($probe.ExitCode -ne 0 -or $probe.StandardOutput.ReadToEnd().Trim() -ne $version) {
            throw "Missing or incorrect jnl version in $path"
        }
    }
    $start = [Diagnostics.ProcessStartInfo]::new("$path/$executable")
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    if ($Capture) {
        $start.ArgumentList.Add('--smoke-screenshot')
        $start.ArgumentList.Add($shots)
    } else { $start.ArgumentList.Add('--self-test') }
    Write-Host "Testing $path $($start.ArgumentList)"
    $process = [Diagnostics.Process]::Start($start)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    if (!$process.WaitForExit(90000)) {
        Write-Host "Window: $($process.MainWindowTitle)"
        $process.Kill($true)
        throw "Timeout running $($start.ArgumentList)"
    }
    Write-Host "Exit $($process.ExitCode)"
    if ($errors.Wait(5000)) { Write-Host $errors.Result }
    if (!$output.Wait(5000)) { throw 'Child retained the diagnostic output handle' }
    $report = $output.Result
    Write-Host $report
    if ($process.ExitCode -ne 0 -or !$report -or ($report | ConvertFrom-Json).status -ne 'pass') {
        throw "Application failed ($($process.ExitCode)) $($start.ArgumentList)"
    }
}
Test-HostPackage $portable
. "$PSScriptRoot/display.ps1"
try {
    [JNLTestDisplay]::Expand()
    Test-HostPackage $portable -Capture
} finally { [JNLTestDisplay]::Restore() }
foreach ($scale in 100,150) {
    foreach ($name in 'window','webview') {
        $path = "$shots/$name-$scale.png"
        $picture = [System.Drawing.Image]::FromFile($path)
        try {
            Write-Host "$name $scale% $($picture.Width) x $($picture.Height)"
            if ($name -eq 'window' -and ($picture.Width -ne 1600 -or $picture.Height -ne 1000)) {
                throw 'Unexpected window dimensions'
            }
            if ($name -eq 'window') {
                # The CI fixture starts in dark mode. Catch an unpainted sheet
                # behind the translucent toolbar past the virtual monitor edge.
                $white = 0
                foreach ($x in 1040..1260) {
                    $pixel = $picture.GetPixel($x, 54)
                    if ($pixel.R -gt 245 -and $pixel.G -gt 245 -and $pixel.B -gt 245) { $white++ }
                }
                if ($white -gt 200) { throw "Missing backdrop at $scale%" }
            }
            if ((Get-Item $path).Length -lt 12000) { throw "Empty capture $path" }
        } finally { $picture.Dispose() }
    }
}
$installer = (Get-Item "$folder/*-Setup.exe").FullName
function Invoke-SetupTest($file) {
    Write-Host "Running $file"
    $process = Start-Process $file -ArgumentList '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART' -PassThru
    if (!$process.WaitForExit(60000)) {
        $process.Kill($true)
        throw "Timeout running $file"
    }
    if ($process.ExitCode) { throw "Setup failed ($($process.ExitCode))" }
}
Invoke-SetupTest $installer
if ((Get-Item $rollExtension).GetValue('') -ne 'JiGuang.NegativeLab.Image') { throw 'Roll packages do not open with JNL' }
# Another program chosen for roll packages stays.
Set-ItemProperty $rollExtension -Name '(default)' -Value 'Existing.Roll.Handler'
Invoke-SetupTest $installer
if (!(Test-Path "$installed/$executable") -or !(Test-Path $command) -or
    !((Get-Item $openWith).GetValueNames() -contains 'JiGuang.NegativeLab.Image') -or
    !((Get-Item $rollOpenWith).GetValueNames() -contains 'JiGuang.NegativeLab.Image') -or
    (Get-Item $rollExtension).GetValue('') -ne 'Existing.Roll.Handler' -or
    !(Test-Path "$env:APPDATA/Microsoft/Windows/Start Menu/Programs/JiGuang Negative Lab.lnk")) {
    throw 'Per-user upgrade or registration failed'
}
Set-ItemProperty $rollExtension -Name '(default)' -Value 'JiGuang.NegativeLab.Image'
Test-HostPackage $installed
Write-Host 'Verifying loopback feed, interrupted downloads and signature rejection'
$bin = swift build -c release --show-bin-path
node "$PSScriptRoot/../../Tests/WindowsServices/loopback.mjs" $installer "$bin/jnl-update-check.exe" `
    "$installed/$executable" 1 "$env:RUNNER_TEMP/feed-probe" stage
if ($LASTEXITCODE) { throw 'Loopback updater failed' }
Invoke-SetupTest "$installed/unins000.exe"
if ((Test-Path "$installed/$executable") -or (Test-Path $command) -or (Test-Path $rollExtension)) { throw 'Uninstall failed' }

# Exercise the normal launch path, including two different working directories.
# This uses the clipboard only inside the disposable GitHub-hosted desktop.
$probe = "$env:RUNNER_TEMP/JNL instance"
Copy-Item $portable $probe -Recurse
Copy-Item "$PSScriptRoot/test-instance.html" "$probe/ui/index.html" -Force
function Start-HostInstance($directory, $files) {
    $start = [Diagnostics.ProcessStartInfo]::new("$probe/$executable")
    $start.UseShellExecute = $false
    $start.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    $start.WorkingDirectory = (New-Item -ItemType Directory "$probe/$directory").FullName
    foreach ($file in $files) { $start.ArgumentList.Add($file) }
    return [Diagnostics.Process]::Start($start)
}
# Something else keeps opening the clipboard, like clipboard history or a remote
# desktop does. Copying has to get past it.
$busy = Start-Job {
    Add-Type -Namespace JNL -Name Clipboard -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool OpenClipboard(IntPtr window);
[DllImport("user32.dll")] public static extern bool CloseClipboard();
'@
    'holding'
    while ($true) {
        if ([JNL.Clipboard]::OpenClipboard([IntPtr]::Zero)) {
            Start-Sleep -Milliseconds 40
            [void][JNL.Clipboard]::CloseClipboard()
        }
        Start-Sleep -Milliseconds 20
    }
}
for ($attempt = 0; $attempt -lt 150 -and !(Receive-Job $busy -Keep); $attempt++) { Start-Sleep -Milliseconds 200 }
if (!(Receive-Job $busy -Keep)) { throw 'Clipboard contention did not start' }
$first = Start-HostInstance 'first' @('底片 1.nef')
try {
    if (!$first.WaitForInputIdle(15000)) { throw 'Primary instance did not start' }
    $second = Start-HostInstance 'second' @('frame 2.jpg','frame 3.bmp')
    if (!$second.WaitForExit(15000)) {
        $second.Kill($true)
        throw 'Second launch did not forward files'
    }
    if ($second.ExitCode) { throw 'Second launch failed' }
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        Start-Sleep -Milliseconds 500
        $message = Get-Clipboard -Raw -ErrorAction SilentlyContinue
        if ($message -eq 'JNL ready to close') { break }
        if ($message -like 'JNL error *') { throw $message }
        if ($first.HasExited) { throw 'Primary instance exited prematurely' }
    }
    $first.Refresh()
    if ($message -ne 'JNL ready to close') {
        throw "Instance verification timed out, clipboard '$message', responding $($first.Responding)"
    }
    Remove-Job $busy -Force
    if (!$first.CloseMainWindow() -or !$first.WaitForExit(15000) -or $first.ExitCode -or
        (Get-Clipboard -Raw) -ne 'JNL close acknowledged') { throw 'Native close handshake failed' }
    Write-Host 'Passed launch, forwarding, Unicode clipboard, appearance, fullscreen and close handshake'
} finally {
    Remove-Job $busy -Force -ErrorAction SilentlyContinue
    if (!$first.HasExited) { $first.Kill($true) }
}
