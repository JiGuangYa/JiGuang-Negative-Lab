param(
    [Parameter(Mandatory)] [string] $OutputDirectory,
    [ValidateSet('develop','strip','update','empty','zoom','color','settings','export','crop','mask','queue','split','palette')] [string] $Scene = 'develop',
    [ValidateSet('100','125','150')] [string[]] $Scales = @('100','125','150'),
    [ValidateSet('dark','light')] [string[]] $Themes = @('dark','light')
)
$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
foreach ($n in 'HTTP_PROXY','HTTPS_PROXY','NO_PROXY') { Set-Item "env:$n" ([Environment]::GetEnvironmentVariable($n,'User')) }
$ErrorActionPreference = 'Stop'
$bin = (Resolve-Path "$PSScriptRoot/../../../.build/windows").Path
$out = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
$env:TEMP = $env:TMP = (New-Item -ItemType Directory -Force "$out/temp").FullName
foreach ($n in 'LIBRARY','PRESETS','FILM_STRIP_TEMPLATES','COLOR_LOOKS','EXPORT_QUEUE','EXPORT_DESTINATION') {
    Set-Item "env:JNL_${n}_PATH" "$out/temp/$n"
}
$env:JNL_DEFAULTS_SUITE = 'JNL-Review-' + [guid]::NewGuid()
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Review {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr GetProp(IntPtr hwnd, string name);
}
'@
$env:JNL_REVIEW_SCENE = $Scene
foreach ($scale in $Scales) {
    $env:JNL_REVIEW_SCALE = $scale
    foreach ($theme in $Themes) {
        $env:JNL_REVIEW_THEME = $theme
        $file = "$out/$Scene-$scale-$theme"
        $process = Start-Process "$bin/stage/JiGuangNegativeLabWindows.exe" -ArgumentList "--smoke-screenshot `"$out`"" -PassThru -RedirectStandardOutput "$file.log"
        try {
            $limit = [DateTime]::UtcNow.AddSeconds(20)
            while (![Review]::GetProp($process.MainWindowHandle, 'JNL.ReviewReady').ToInt64()) {
                if ($process.HasExited -or [DateTime]::UtcNow -gt $limit) { throw "No ready frame for $file" }
                Start-Sleep -Milliseconds 100
                $process.Refresh()
            }
            # Allow first preview, overscan thumbnails and DWM transitions to settle.
            Start-Sleep -Milliseconds 1800
            & "$bin/capture.exe" $process.Id "$file.png"
            if ($LASTEXITCODE) { throw "Capture failed for $file" }
        } finally {
            if (!$process.HasExited) {
                [void]$process.CloseMainWindow()
                if (!$process.WaitForExit(5000)) { $process.Kill(); $process.WaitForExit() }
            }
            $process.Dispose()
        }
    }
}
