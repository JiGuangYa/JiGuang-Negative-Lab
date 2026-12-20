# JiGuang Negative Lab on Windows

The Windows x64 host runs on Windows 10 and 11 with Microsoft Edge WebView2
Evergreen. Extract the whole zip before running `JiGuangNegativeLabWindows.exe`,
or use the per-user installer. The installer registers Open With without
changing default image associations.

The host and the TypeScript UI are developed in separate batches. A host-only
build can run `--self-test` and `--smoke-screenshot <directory>` without the UI.
A regular launch needs the compiled `ui/index.html` beside the executable.
The Studio endpoint currently reports capabilities only.

## Build on Windows

Use a full Git checkout, x64 Swift 6.3.2 with Visual Studio C++ build tools and
the Windows 11 SDK, PowerShell 7, Evergreen, Node 23.11.1 and pnpm 10.15.1.
Run from the repository root. Resource compilation reads `VERSION` and
`git rev-list --count HEAD`. Repeat it after changing commits. A shallow
checkout cannot produce the macOS build number.

```powershell
./packaging/windows/resources.ps1
if (Test-Path ui/package.json) {
    Push-Location ui
    pnpm install --frozen-lockfile
    pnpm typecheck
    pnpm test
    pnpm build
    Pop-Location
}
swift test
swift build -c release
./packaging/windows/package.ps1
$exe = '.build/windows/stage/JiGuangNegativeLabWindows.exe'
& $exe --self-test | Out-Host
& $exe --smoke-screenshot .build/windows/screenshots | Out-Host
```

The GUI subsystem does not open a console. Pipe diagnostic output to wait for
the process in PowerShell. To run a debug build, copy the staged `ui` directory
beside the debug executable. Use `--devtools` in release builds for browser
debugging. Normal builds turn off default browser menus, status bar, zoom and
browser keyboard accelerators. The WIC CLI is still included.

The verified SDK is checked in so compilation works offline. To reproduce it,
run `python3 scripts/vendor-webview2.py` with Python 3.9 or newer. The script
checks the NuGet SHA-256 before extracting the two Win32 headers, x64 static
loader and licence. On macOS run `swift scripts/windows-icon.swift` to rebuild
the ten PNG sizes in the ICO from the original ICNS. Dependency pins are in
`Support/ThirdPartyNotices.md`.

## Window and browser

The executable embeds the manifest, icon and version via the Windows resource
compiler. The single UI thread owns the COM STA, message pump and WebView.
The process uses a session-local mutex. A second launch resolves relative paths
in its own working directory and forwards a JSON array over bounded
`WM_COPYDATA`. Swift queues paths until the page posts `ui.ready`. The host
stores appearance and per-display normal/maximized placement under
`HKCU\Software\JiGuang\Negative Lab`. A removed display falls back to a visible
default placement. `WM_DPICHANGED` applies the suggested rectangle. WebView2
normally tracks monitor DPI itself.

On Windows 11 the host requests the main-window Mica material and rounded
corners. The native caption and client area share one
[DWM-extended frame](https://learn.microsoft.com/windows/win32/api/dwmapi/nf-dwmapi-dwmextendframeintoclientarea).
Keeping the real overlapped caption above the child HWND leaves the native
buttons, system menu, drag, resize and maximize hover for Snap Layouts in
Windows' hands. This also avoids a browser child obscuring custom non-client
hit targets. On recent runtimes
[WebView2 non-client regions](https://learn.microsoft.com/microsoft-edge/webview2/reference/win32/icorewebview2settings9)
let the web toolbar participate in dragging via `app-region: drag`. Interactive
controls inside it use `app-region: no-drag`. The native caption remains usable
on older runtimes. Windows 10 uses its standard caption and a solid themed
client. System contrast and transparency preferences take precedence over Mica.
An accepted DWM attribute cannot prove that a remote session or GPU actually
renders the material.

The WebView uses `%LOCALAPPDATA%\JiGuang Negative Lab\WebView2` and a transparent
background set before creation and again on the controller. Only
`https://app.jnl.local/` maps to the executable's adjacent `ui` folder.
Top-level navigation and message origins are checked, browser popups are
blocked, and external links require an explicit HTTP(S) host call. Web messages
are copied and posted to the Win32 queue before Swift dispatch, so a modal dialog
cannot reenter a WebView2 event callback. No HTTP listener is needed.
Missing Evergreen prompts for the [Microsoft bootstrapper](https://learn.microsoft.com/microsoft-edge/webview2/concepts/distribution).

## Bridge version 1

Use the [architecture envelopes](cross-platform-architecture.md#bridge-envelope-windows-ui--swift-host).
Requests carry UUID strings and object parameters. The router returns either
`result` (null for void) or a structured error with `code` and `message`.
The bootstrap `StudioBridgeEndpoint.call(_:params:)` handles `studio.hello`
(version, build, bridgeVersion, webView2, capabilities). Other Studio calls
return `not_available`. Replace that endpoint when linking JNLStudioBridge.
The shell has no developing, persistence or export policy.

| Method | Parameters | Result |
| --- | --- | --- |
| `host.pick` | `kind` = import, flat, folder, preset, savePreset or cube, optional `name` | Array of paths, empty on cancel |
| `host.openFiles` | Empty | Multi-select image paths |
| `host.pickFolder`, `host.saveFile` | Optional save `name` | Path or null |
| `host.reveal` | `path` or `url` | Select in Explorer |
| `host.openURL` | `url` | Open in default browser |
| `host.window` | `action` = minimize, maximize, restore, close or toggleFullscreen | Void |
| `host.close` | Empty | Void |
| `host.theme`, `host.setTheme` | Empty or `mode` = dark (default), light or system | Current appearance |
| `host.readClipboard`, `host.writeClipboard` | Empty or `text` | String or void |
| `host.taskbar` | `state` = none, indeterminate, normal, error or paused, `percent` 0–100, `count` | Void |
| `host.badge` | `count`, `failed` | Void, failure count takes priority |
| `host.paths` | Empty | `appData` under roaming APPDATA, `pictures`, `temp` |

The page posts `{v:1,kind:"event",event:"ui.ready",payload:{}}` after its first
paint, including in mock mode. The host sends `host.themeChanged` on readiness
and system changes with mode, dark, accent (#RRGGBB), highContrast,
reducedTransparency, reducedMotion and mica. `host.filesDropped` and
`host.openRequested` carry `{paths:string[]}`. The injected drop handler uses
`postMessageWithAdditionalObjects` to obtain actual file paths from WebView2.

Pass a validated `PixelFrame` to `WindowsHost.send(_:forceURL:)` on the STA.
Swift owns the native buffer until [read-only posting](https://learn.microsoft.com/microsoft-edge/webview2/reference/win32/icorewebview2_17)
returns. In `sharedbufferreceived`, read `additionalData` for the versioned
pixels object and release the JS view with `chrome.webview.releaseBuffer`
after upload. Without shared-buffer support the identical metadata arrives
as ordinary JSON. Fetch `https://pixels.jnl.local/<bufferId>` once. The host
serves raw bytes with no-store and app-only CORS, retires each ID on read,
bounds pending transfers and drops unread frames on navigation.

## CI, artifacts and limitations

The Windows Server 2025 job caches the Swift installer and pnpm store, builds
the UI when present, runs Swift tests and WIC CLI checks, and compiles release
executables. Inno Setup 6.4.3 installs to
`%LOCALAPPDATA%\Programs\JiGuang Negative Lab` with a stable AppId, Start
shortcut and uninstall entry. CI extracts the zip, removes developer paths
from PATH, runs both modes, installs twice, checks registration, tests the
installed app and removes it. The `JNL-Windows` artifact carries the installer,
zip and SHA-256 sidecars. On a matching version tag the job verifies both
digests before uploading to an existing draft release. Tags require a UI build.

The hidden self-test uses a temporary browser profile and checks handshake,
errors, known folders, a theme event, shared bytes and one-use URL bytes.
The screenshot mode waits for `ui.ready` at `index.html?mock=1`, or executes
the same live bridge diagnostics when no UI package exists. The
`JNL-Windows-Screenshots` artifact contains PrintWindow and CapturePreview
PNGs at 100% and 150%. Both use a 1600 × 1000 outer window. CI changes the
WebView2 rasterization scale without changing the runner's desktop DPI.
Native caption metrics remain at the runner DPI. Check physical monitor
transitions, Mica, startup flash and Snap Layouts on a Windows 11 desktop.

These builds are unsigned. The existing WIC decoder depends on installed
codecs for optional formats. Studio functionality, RAW decoding via LibRaw,
photo export encoding and updating are separate integration phases.
