# Capture one JNL window

Build from the repository root on Windows with the Visual Studio x64 C++ tools and Windows SDK (tested with SDK 26100). The binary uses the SDK's C++/WinRT headers, D3D11 and Windows.Graphics.Capture. It requires a graphics device and an interactive Windows session with window capture available.

```powershell
cmd /c scripts\windows\capture-window\build.cmd
```

For a **known JNL test process**, pass its PID and a PNG destination in an existing directory. For example, if `$process` is the result of starting an isolated JNL test with `Start-Process -PassThru`, run the following in the same interactive session.

```powershell
& .\.build\windows\capture.exe $process.Id "$env:TEMP\jnl-window.png"
if ($LASTEXITCODE) { throw 'Window capture failed' }
```

The tool verifies the executable name, process ID, visible main window and JNL class. It binds the capture item directly to that HWND with [CreateForWindow](https://learn.microsoft.com/windows/win32/api/windows.graphics.capture.interop/nf-windows-graphics-capture-interop-igraphicscaptureiteminterop-createforwindow) and rechecks its owner. Cursor capture is disabled. A minimized, missing or resizing window, denied permission, device failure or timeout fails the command. There is no monitor, desktop or rectangular capture path. The PNG contains just the composed JNL window. An existing output file with that name is replaced after reading a frame.

## Repeatable review

Build the release app, UI, staging folder and capture tool first. Run the script in an interactive session with a fresh scratch directory.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\windows\capture-window\review.ps1 -OutputDirectory "$env:TEMP\jnl-window-review" -Scene develop
```

The script launches only the staged app in mock smoke mode, assigns temporary library, defaults, export and WebView2 locations, waits for the JNL ready property and a settled frame, captures, then closes each process in a `finally` block. It does not activate the window or change display settings. The default matrix uses dark and light at 100, 125 and 150 percent WebView2 rasterization. For a single frame add `-Scales 125 -Themes dark`. The available scenes are `develop`, `zoom`, `strip`, `color`, `crop`, `mask`, `settings`, `export`, `queue`, `split`, `palette`, `update` and `empty`.

On the shared review PC, build under your own batch directory. Use its interactive helper from SSH with the GUI lock. The following example is for batch F. Change both paths for any other worktree.

```powershell
$env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' + [Environment]::GetEnvironmentVariable('Path','User')
foreach ($n in 'HTTP_PROXY','HTTPS_PROXY','NO_PROXY') { Set-Item "env:$n" ([Environment]::GetEnvironmentVariable($n,'User')) }
$lock = 'C:\jnl\gui.lock'
while ($true) {
    try { New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null; break }
    catch { if (!(Test-Path $lock)) { throw }; Start-Sleep -Seconds 5 }
}
try {
    & C:\jnl\tools\Invoke-Interactive.ps1 -Script C:\jnl\f\scripts\windows\capture-window\review.ps1 -Arguments @('C:\jnl\tmp\f\review','develop')
} finally {
    Remove-Item $lock
}
```

Check the helper result and the per-window JSON logs. A successful integrated caption reports `status=pass`, `overlay=1` and both `DWM=9` and `hit=9` for the native maximize target. `mica=1` indicates that DWM accepted the material. Check the original PNG as well. Inactive windows often show only the solid Mica base. See the [observed results](../../../docs/windows-ui.md#real-windows-design-review).
