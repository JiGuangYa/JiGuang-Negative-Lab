# Run from a full checkout after swift build -c release. Full uses the
# checksum-pinned 24 MP Sony RAW. CI uses a tiny checked-in DNG.
param([switch]$CI, [switch]$ReportOnly)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
Push-Location "$PSScriptRoot/../.."
try {
    if (!$CI) { node Tests/WindowsServices/fetch-raw.mjs }
    $bin = swift build -c release --show-bin-path
    $start = [Diagnostics.ProcessStartInfo]::new("$bin/jnl-windows-perf.exe")
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    if ($CI) { $start.Arguments = '--ci' }
    $root = Join-Path ([IO.Path]::GetTempPath()) "jnl-bench-$([guid]::NewGuid())"
    New-Item -ItemType Directory $root | Out-Null
    foreach ($n in 'LIBRARY','PRESETS','FILM_STRIP_TEMPLATES','COLOR_LOOKS','EXPORT_QUEUE','EXPORT_DESTINATION') {
        $start.Environment["JNL_${n}_PATH"] = "$root/$n"
    }
    $start.Environment['JNL_DEFAULTS_SUITE'] = "jnl-perf-$([guid]::NewGuid())"
    $start.Environment['TEMP'] = $start.Environment['TMP'] = $root
    $process = [Diagnostics.Process]::Start($start)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $peak = 0
        $timer = [Diagnostics.Stopwatch]::StartNew()
        while (!$process.WaitForExit(50)) {
            if ($timer.Elapsed.TotalMinutes -gt 12) { throw 'Engine benchmark timed out' }
            $process.Refresh()
            if (!$process.HasExited) { $peak = [Math]::Max([long]$peak, $process.PeakWorkingSet64) }
        }
        if ($process.ExitCode -or !$peak) { throw "Benchmark exit $($process.ExitCode) $($output.Result)" }
        $report = $output.Result | ConvertFrom-Json -AsHashtable
        $report.peakMiB = [Math]::Ceiling($peak / 1MB)
        $report | ConvertTo-Json
    } finally {
        if (!$process.HasExited) { $process.Kill(); $process.WaitForExit() }
        $process.Dispose()
        Remove-Item -LiteralPath $root -Recurse -Force
    }
    $limits = @{
        'tiff.headersMs'=2000; 'raw.headersMs'=2000
        'tiff.previewMs'=2500; 'raw.previewMs'=3000
        'tiff.thumbnailsMs'=20000; 'raw.thumbnailsMs'=45000
        refineP95Ms=300; heal400P95Ms=300; zoomMs=6000; peakMiB=2400
        'full.100.ms'=250; 'full.1000.ms'=800; 'edit.1000.ms'=150
        'edit.1000.bytes'=65536
    }
    if ($CI) {
        # Shared runners can be CPU throttled. Catch native-size allocations
        # and accidental full snapshots independently of scheduling noise.
        foreach ($key in @($limits.Keys)) {
            if ($key -match 'ms$') { $limits[$key] *= 10 }
        }
        $limits.peakMiB = 1024
        $limits.exportSmallMs = 15000
    } else {
        $limits.export24Ms = 12000
        $limits.export50Ms = 25000
        $limits['full.5000.ms'] = 2500
        $limits['edit.5000.ms'] = 200
        $limits['edit.5000.bytes'] = 65536
    }
    $fail = foreach ($key in $limits.Keys) {
        if (!$report.Contains($key) -or $report[$key] -le 0 -or $report[$key] -gt $limits[$key]) {
            "$key = $($report[$key]) (budget $($limits[$key]))"
        }
    }
    if ($fail) {
        if (!$ReportOnly) { throw ($fail -join ", ") }
        Write-Warning ($fail -join ", ")
    }
} finally { Pop-Location }
