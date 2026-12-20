# JiGuang Negative Lab on Windows

The Windows x64 host runs on Windows 10 and 11 with Microsoft Edge WebView2
Evergreen. Extract the whole zip before running `JiGuangNegativeLabWindows.exe`,
or use the per-user installer. The installer registers Open With without
changing default image associations.

A regular launch loads the compiled `ui/index.html` beside the executable and
uses the shared Swift library, development engine and export queue. The shell
can run `--self-test` and `--smoke-screenshot <directory>` without the UI.
See [Windows UI development](windows-ui.md) for the browser and real-host tests.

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
Resource compilation imports native dialog labels from both shared Localizable.strings files. The picker filter
and installer registrations use the same `packaging/windows/import-extensions.txt`.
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
With a modern runtime, the host adjusts the top inset in WM_NCCALCSIZE.
A clipped container HWND keeps the browser clear of the native caption
buttons and resize strip. The host gives
[DwmDefWindowProc](https://learn.microsoft.com/windows/win32/api/dwmapi/nf-dwmapi-dwmdefwindowproc)
first refusal and checks that DWM reports HTMAXBUTTON before enabling the
overlay. If the session has no native hit target it restores standard chrome.
This retains the native system menu and the maximize hit target for
[Snap Layouts](https://learn.microsoft.com/windows/apps/desktop/modernize/ui/apply-snap-layout-menu).
The workspace requires 960 CSS pixels across. Its 980-DIP minimum outer
width excludes narrower snap zones.
The injected style reserves the button inset on the header row containing
the stable `shell.menu` feature marker or an explicit `data-jnl-titlebar`.
On recent runtimes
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
In normal mode `WindowsStudio` creates one `StudioBridge` with a real
`LibraryStore`. Swift's main actor runs independently of the window STA.
`WindowMailbox` hands WebView2 calls and native pickers back to that STA.
The bootstrap endpoint is reserved for shell diagnostics.

- `studio.hello` returns version, build, bridge version, runtime and capabilities
  including `studio: true`. `studio.state` waits for startup and subscribes the
  page to coalesced state events. Revisions increase across requests and events.
- `studio.command` takes a typed command. Progress, notices and structured errors
  arrive through `studio.progress`, `studio.notice` and `studio.error`. Glass
  sheets receive `studio.prompt` and reply once via `studio.respond` with the
  prompt UUID and optional text. Omitted text cancels. Navigation cancels all
  pending prompts. File and folder pickers stay native.
- `studio.preview` sends binary pixels separately. Only the newest revision
  per purpose can replace the displayed frame. `studio.cancel` takes a request
  UUID. `studio.close` flushes changes and resolves to a Boolean after any
  unsaved-work sheet. Only then may the page request `host.close`.

The [generated contract](../ui/src/bridge/generated/schema.json) enumerates
payloads and results. The shell methods are listed below.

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
`host.openRequested` carry `{paths:string[]}`. After readiness the native close button sends
`host.closeRequested`. The UI checks for unsaved work and confirms via
`host.close`, which must reach the native transport in mock mode too.
The injected drop handler uses
`postMessageWithAdditionalObjects` to obtain actual file paths from WebView2.

Pass a validated `PixelFrame` to `WindowsHost.send(_:forceURL:)` on the STA.
Swift owns the native buffer until [read-only posting](https://learn.microsoft.com/microsoft-edge/webview2/reference/win32/icorewebview2_17)
returns. In `sharedbufferreceived`, read `additionalData` for the versioned
pixels object and release the JS view with `chrome.webview.releaseBuffer`
after upload. Without shared-buffer support the identical metadata arrives
as ordinary JSON. Fetch `https://pixels.jnl.local/<bufferId>` once. The host
serves raw bytes with no-store and app-only CORS. It retires each ID on read,
discards older revisions for the same purpose and clears outstanding frames
on navigation. The maximum is eight pending URLs per WebView.

## Storage and isolation

The Studio root is the LocalAppData known folder plus `JiGuang Negative Lab`.
The shell's older `host.paths.appData` is a roaming path and is independent
of this root. The default WebView2 profile is under `WebView2`. Decoded scans
and thumbnails are held in memory. The library links to the originals.

| Override | Default |
| --- | --- |
| `JNL_LIBRARY_PATH` | `%LOCALAPPDATA%\JiGuang Negative Lab\library.json` |
| `JNL_PRESETS_PATH` | `presets.json` beside the library |
| `JNL_COLOR_LOOKS_PATH` | `color-looks.json` beside the library |
| `JNL_FILM_STRIP_TEMPLATES_PATH` | `film-strip-templates.json` beside the library |
| `JNL_EXPORT_QUEUE_PATH` | `export-queue.json` beside the library |
| `JNL_EXPORT_DESTINATION_PATH` | `Exports` under the Studio root |
| `JNL_DEFAULTS_SUITE` | Foundation UserDefaults for the application |

The real-host tests override every row and set `WEBVIEW2_USER_DATA_FOLDER` to
a fresh directory. With an isolated defaults suite the shell skips its normal
HKCU appearance and window placement persistence. The recovery test checks
the saved appearance after starting a second process with the same suite.

## Rendering and platform adapters

The renderer produces transfer-encoded Display P3 RGBA8 for the screen.
The header and canvas both specify Display P3, so Chromium can map to the
monitor profile on narrow and wide gamut displays. Sending those bytes
directly avoids an extra conversion or expansion to half floats. Exports
use the independently selected depth and colour space. Gesture previews
sample the cached linear scan at 320 px, then Studio renders at the selected
1800, 2600 or 3600 px quality. A settled zoom requests the visible rectangle
from the detail engine. The contact sheet requests thumbnails on demand.

`Sources/JNLWindowsApp/StudioHost.swift` constructs
`PortableEngine(decoder:encoder:)`. The package protocols live in
`Sources/JNLStudioBridge/PortableEngine.swift`.

- `ScanDecoder.decode(_:orientation:maxDimension:)` returns a `DecodedScan`
  with a top-first Float32 linear sRGB `LinearImage`, original `ImageMetadata`
  and `HealInput`. A nil limit requests native resolution. Supply RAW
  orientation and infrared data here. The interim Windows adapter linearizes
  the existing 8-bit WIC decoder output. Adopt `ScanHeaderReader` when a
  metadata query can avoid decoding. For sensor RAW, the engine uses the
  EXIF flag to orient the native dimensions and sets the healing preview
  flag per request, so the decoder can reuse one image across targets.
- `ScanEncoder.encode(to:recipe:metadata:rows:)` consumes the renderer stream
  by calling `rows` with a throwing closure taking the first row index and
  a `RenderedPixels` strip. Preserve the queue's exclusively created file
  identity. Throw on failure and return false only for metadata loss. The
  default `CompositeEncoder` writes uncompressed TIFF in strips or uses a
  full-frame WIC JPEG compressor. Both include ICC and optional XMP.
- A native writer that manages its own row loop implements `ScanExporter`
  directly. It receives the full request, normalized recipe and source URL
  for EXIF. The Windows codec adapters can then be written as follows.

```swift
struct WindowsScanDecoder: ScanHeaderReader {
    func metadata(for url: URL) throws -> ImageMetadata {
        try WindowsImageDecoder.metadata(for: url)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        let (image, metadata) = try WindowsImageDecoder.decode(
            url: url, maxDimension: maxDimension, rawSourceOrientation: orientation)
        return DecodedScan(image, metadata: metadata, input: StudioGeometry.isRAW(url)
            ? .raw(lensCorrection: false, preview: true) : .scan)
    }
}

struct WindowsScanExporter: ScanExporter {
    let version: String
    func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                metadata: ExportMetadata?, sourceURL: URL) throws -> Bool {
        try WindowsImageEncoder.export(request, to: file, recipe: recipe,
            metadata: metadata, version: version, sourceURL: sourceURL)
    }
}
```

- Pass an `UpdateController` as `updater:` to `StudioBridge` and start the
  controller from the platform host when its installer and verified feed are
  available. Pass `installOnQuit: updateHost.installOnQuit` to avoid relaunching
  after an ordinary quit. The Windows host translates the signed installer
  feed to the shared controller's archive cache key. Keep its download and
  verification methods together. `checkUpdates` reports failures without native dialogs. The
  `restartUpdate` command rechecks pending work and flushes edits. A confirmed
  quit applies an eligible staged update. Builds without a provider disable
  the check command.

## CI, artifacts and limitations

The Windows Server 2025 job caches the Swift installer and pnpm store, builds
the UI when present, runs Swift tests and WIC CLI checks, and compiles release
executables. Inno Setup 6.4.3 installs to
`%LOCALAPPDATA%\Programs\JiGuang Negative Lab` with a stable AppId, Start
shortcut and uninstall entry. CI extracts the zip, removes developer paths
from PATH, runs both modes, installs twice, checks registration, tests the
installed app and removes it. A separate disposable copy runs two normal
launches from different working directories using a CI-only page. It verifies
Unicode paths, single-instance forwarding, clipboard round trips, theme and
fullscreen changes and the native close handshake.
The `JNL-Windows` artifact carries the installer,
zip and SHA-256 sidecars. On a matching version tag the job verifies both
digests before uploading to an existing draft release. Tags require a UI build.

The hidden self-test uses a temporary browser profile and checks handshake,
errors, known folders, a theme event, shared bytes and one-use URL bytes.
The screenshot mode waits for `ui.ready` at `index.html?mock=1`, or executes
the same live bridge diagnostics when no UI package exists. The
`JNL-Windows-Screenshots` artifact contains PrintWindow and CapturePreview
PNGs at 100% and 150%. Both use a 1600 × 1000 outer window. On the
disposable runner only, the test temporarily requests a display mode at least
that large and restores it after capture. CI changes WebView2 rasterization
scale without changing desktop DPI.
Native caption metrics remain at the runner DPI.

Some hosted service desktops return black pixels even when PrintWindow succeeds.
The capture checks both regions. If necessary it requests the non-client frame
via WM_PRINT, then [DrawCaption](https://learn.microsoft.com/windows/win32/api/winuser/nf-winuser-drawcaption)
for the HWND. If the child surface is missing, it composites the actual
CapturePreview pixels at the measured client offset over the themed solid
background. `capture100` and `capture150` in the JSON report identify the
capture path for each PNG. A fallback image cannot validate DWM materials.
Check physical monitor transitions, Mica, startup flash and Snap Layouts on a Windows 11 desktop.

The job also checks both platforms’ feature markers and the generated bridge
files and drives the staged app through WebView2 CDP. Physical latency checks
are opt-in. These builds are unsigned. High-precision decoding, RAW, infrared,
full metadata support and the Windows installer update provider require the
platform services integration.
