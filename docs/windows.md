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
./packaging/windows/codecs.ps1     # LibRaw, Little CMS, IJG JPEG, zlib; once and after codec upgrades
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
- `studio.delta` carries a generated `StateDelta`. Apply it only to
  `baseRevision`. Its `state` replaces scalar and optional fields, including
  cleared values. Merge the changed metadata by UUID, reuse the previous
  filter and missing lists when flagged, and install each asset replacement
  at its roll and frame indices after checking its UUID. A revision gap or
  mismatched UUID requires a fresh `studio.state` request. Changes to roll
  headers, membership or order send a full state. Ship UI and host together.
- `studio.command` takes a typed command. Progress, notices and structured errors
  arrive through `studio.progress`, `studio.notice` and `studio.error`. The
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
| `host.pick` | `kind` = import, flat, folder, preset, savePreset, template, saveTemplate or cube, optional `name` | Array of paths, empty on cancel |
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
| `JNL_SMART_ALBUMS_PATH` | `smart-albums.json` beside the library |
| `JNL_PHOTO_ALBUMS_PATH` | `photo-albums.json` beside the library |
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
  and `HealInput`. A nil limit requests native resolution. `ScanHeaderReader`
  adds a metadata query that never decodes pixels. For sensor RAW, the engine
  uses the EXIF flag to orient the native dimensions and sets the healing
  preview flag per request. Detail and export use native pixels.
- `ScanEncoder.encode(to:recipe:metadata:rows:)` consumes the renderer stream
  in strips. `CompositeEncoder` (uncompressed TIFF strips or a full-frame JPEG
  callback) serves the macOS devhost. A native writer that owns its row loop
  implements `ScanExporter` directly and receives the full request, the
  normalized recipe and the source URL for EXIF. Preserve the queue's
  exclusively created file identity, throw on failure and return false only
  for lost metadata.

The Windows host and benchmark share the adapters in
`Sources/JNLWindowsCodecs/WindowsCodecs.swift`.
`WindowsScanDecoder` uses WIC, Little CMS and LibRaw
(16-bit scans, ICC conversion, infrared planes, RAW orientation and capture
metadata) and `WindowsScanExporter` streams TIFF and JPEG through WIC with ICC
profiles, catalog XMP and, for JPEG, the original's capture EXIF.

Each engine keeps at most one decoded scan per lane (contact sheet and
interactive), up to 512 MiB each. A change in file identity, timestamps,
size, orientation or requested decode limit retires it. A drag reuses the
settled source. Thumbnail requests serialize decode and rendering so a long
roll cannot hold a full scan per tile. A new export decode bypasses retention.

WIC scales the display raster. Fresh scanner aperture and density measurements
use the native linear source for the 128 × 96 and 256 × 192 samples.
Scanner dust detection and patch sampling also use the original. RAW
measurements follow the requested edge adjusted for the virtual frame in
sensor axes, before picture edits. LibRaw uses half-size processing at
limits up to 2,000 px when the source can be reduced at least twofold.
For a linear DNG without a colour filter array, LibRaw can still return the
full raster. New DNG imports carry `dngPreviewRevision` 1 on both platforms.
Windows then applies the active crop in native coordinates before downsampling
that raster. Older imports retain the previous preview window, including in
virtual copies. Native detail and export use the same full raster as before.
Untagged sRGB scans over 65,536 pixels use a table of all 16-bit Little CMS
input codes. Embedded ICC and Adobe RGB still use the full colour transform.

The Windows decoder checks the larger of native and output pixel counts at
16 bytes per pixel (20 with infrared) against the smaller of 1,536 MiB and
one fifth of physical memory. WIC may decompress an entire TIFF strip even
for a tile. The limit applies to scaled requests too, before allocating
the linear image. This estimates a single scan's cost, not total process
memory. The real-host tests check a 108 MP RGB16 TIFF, a zero-byte file,
a truncated TIFF and a corrupt CR3 for filename-specific errors followed by
a successful import. A read-only TIFF with non-BMP characters in its name
is also opened on NTFS and, with `JNL_TEST_UNC=1`, through the loopback SMB
share. The latter requires an accessible isolated test folder on drive C.

`WindowsStudio` creates the signed installer updater only for an Inno
installation (`unins000.exe` beside the executable) and never under
`JNL_E2E` or `JNL_DEFAULTS_SUITE`. It passes the `UpdateController` and
`WindowsUpdateHost.installOnQuit` to `StudioBridge` and starts periodic
checks. The web UI confirms restarts and reports results, so the native
notice and confirmation callbacks present nothing. Staged installers live in
`%LOCALAPPDATA%\JiGuang Negative Lab\Updates\Staged`, partial downloads in
the sibling `Partial` folder. The shared controller owns retries and progress;
the bridge sends the latter as `studio.update`, outside the state, so that a
download does not have the library compared several times a second. After an upgrade Inno relaunches the app; the
host reopens it itself only when an already superseding build is installed.
Builds without the updater disable the check command.

## Engine benchmarks

After the Windows release build, run either command from the checkout root
in PowerShell 7. Add `-ReportOnly` to measure a baseline with failing budgets.
The script uses an isolated temporary directory and checks the benchmark's
exit code, measured values and peak working set. Allow 6 GiB free for the
full run plus the [checksum-verified CC0 inputs](../Tests/WindowsServices/raw.json).

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/windows/perf-benchmark.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File scripts/windows/perf-benchmark.ps1 -CI
```

Each roll starts a fresh engine. The benchmark copies 36 separate files per
roll before timing, leaving the OS file cache intact. Inputs are a generated
6000 × 4000 single-strip RGB16 negative and a 24 MP Sony ILCE-6000 ARW.
The first preview and all 36 sequential contact tiles are timed separately
after header import. Each refinement series times 20 settled 1800 px
renders following a draft on a converted TIFF, with and without 400 repairs.
Zoom starts a cold detail engine for a native 32% × 27% rectangle.
Exports include decode, development and 16-bit TIFF file writing.
The process peak includes fixture preparation. Times exclude WebView2.

Windows 11 build 26320, Ryzen AI 7 350 laptop, Swift 6.4.4 release build.
The baseline is `157963b` with the original engine. The optimized run uses
`7417808`. These are single runs, in milliseconds except where marked.
The i5-13600KF desktop was offline during measurement.

| Operation | Baseline | Optimized | Budget |
| --- | ---: | ---: | ---: |
| TIFF headers | 124 | 75 | 2,000 |
| RAW headers | 103 | 90 | 2,000 |
| TIFF first preview | 4,674 | 272 | 2,500 |
| RAW first preview | 3,568 | 390 | 3,000 |
| TIFF all thumbnails | 165,246 | 7,509 | 20,000 |
| RAW all thumbnails | 134,014 | 11,033 | 45,000 |
| Settled refinement p95 | 223 | 91 | 300 |
| With 400 repairs p95 | 537 | 133 | 300 |
| 1:1 detail | 4,002 | 291 | 6,000 |
| 24 MP export | 5,255 | 1,317 | 12,000 |
| 50 MP export | 10,202 | 2,618 | 25,000 |
| Peak working set (MiB) | 993 | 815 | 2,400 |

Bridge timings include constructing the Swift snapshot and serializing the
response or edit event. Each row uses one roll of distinct assets linked
to the same TIFF. Editing changes a single rating. Values are bytes / ms.

| Frames | Initial baseline | Initial optimized | Edit baseline | Edit optimized |
| ---: | ---: | ---: | ---: | ---: |
| 100 | 94,738 / 5.71 | 94,746 / 3.14 | 94,705 / 3.77 | 6,700 / 0.70 |
| 1,000 | 893,832 / 36.38 | 893,839 / 27.90 | 893,799 / 32.50 | 6,704 / 3.98 |
| 5,000 | 4,449,323 / 164.38 | 4,449,294 / 144.41 | 4,449,290 / 153.99 | 6,704 / 16.23 |

The full limits are 250 / 800 / 2,500 ms for the three initial responses
and 150 / 200 ms plus 64 KiB for the two larger single edits. Snapshot
construction still visits the library. A changed filter, large selection,
roll rebase or large per-frame edit can cost more than a single rating.
CI uses three 1920 px TIFFs, three fixture DNGs, three refinements per series,
one small export (15 s), up to 1,000 frames, tenfold timing allowances
for the other operations and a 1,024 MiB peak limit.

For end-to-end latency on a physical workstation use the packaged real-host
suite with `JNL_LATENCY=1`. On the same laptop a 24 MP BMP produced 93
drafts from 93 slider inputs at 13.3 ms p95 input to the second animation
frame after canvas upload. The three settled latencies were 122.5, 134.4
and 120.8 ms, including debounce, IPC and browser scheduling.

To trace a refinement, set `JNL_PREVIEW_TRACE=1` alongside `JNL_LATENCY=1`
when running `latency.spec.ts`. The real-host harness supplies `JNL_E2E=1`
and a disposable `JNL_DEFAULTS_SUITE`. Both are required for host tracing.
In each test directory under `JNL_TEST_ROOT`, merge the lines starting with
`preview ` in `dom.log` and `preview.log` by the second field (epoch ms).
The last input before each paint is the latency origin. A stale full-frame
request can trigger a delta and a retry. Only a current full-frame request
can end a pending edit delay early, and it joins any render already running.

## RAW comparison

Reproduce using the [codec diagnostic](../Tests/WindowsServices/README.md#reproduce-the-comparisons).
All twelve files decoded at native resolution and 800 px in the 20 December
2026 run on the laptop. This historical comparison predates the macOS
extended-highlight default for new analyses. The table compares native
128 × 96 patch grids against macOS 27.3 before
and after independent density development. Each cell gives mean / p99
ΔE00. Both stages must meet 2.0 / 6.0. The separate renderer-only parity
gate uses identical input pixels and retains the stricter 1.0 / 3.0 limits.

| Input | Native | Developed | Result |
| --- | ---: | ---: | --- |
| 799.CR2 Canon EOS 6D | 0.27 / 1.39 | 0.77 / 4.40 | Pass |
| 958.NEF Nikon D7000 | 0.07 / 0.37 | 0.41 / 1.53 | Pass |
| 1346.CR2 Canon EOS 5D | 0.46 / 2.68 | 0.79 / 5.92 | Pass |
| 1971.ARW Sony ILCE-6000 | 0.12 / 0.49 | 0.42 / 1.75 | Pass |
| 828.PEF Pentax K-7 | 6.71 / 7.90 | 10.53 / 36.99 | Fail |
| 865.RAF Fujifilm X-T2 | 7.30 / 13.25 | 9.68 / 29.64 | Fail |
| 880.rw2 Panasonic DMC-GF1 | 8.97 / 13.90 | 1.19 / 7.10 | Fail |
| 912.NRW Nikon Coolpix P330 | 3.06 / 6.61 | 8.23 / 78.56 | Fail |
| 939.DNG iPhone 7 Plus | 5.29 / 17.31 | 25.45 / 81.82 | Fail |
| 1084.ORF Olympus E-M5 | 4.74 / 12.56 | 4.24 / 16.06 | Fail |
| 2663.CR3 Canon EOS M50 | 2.23 / 4.32 | 7.92 / 17.36 | Fail |
| 4272.dng Plustek OpticFilm 8200i SE | 0.41 / 0.80 | 0.06 / 0.51 | Pass |

The scanner needs unity monochrome gains. The EOS M50, X-T2 and P330
now match the reference's native dimensions. The seven failing colour
cameras have no JNL residual calibration. LibRaw and CIRAW differ before
development, and automatic density anchors can amplify those differences.
These single scenes do not establish a general camera correction. The
comparison reports all failures and exits unsuccessfully when any remain.

## AVIF codec build prerequisites

The pinned AVIF encoder build uses the Git for Windows Perl executable (`usr\\bin\\perl.exe`) when `perl.exe` is not already on PATH. NASM must also be installed and available as `nasm.exe` on PATH. `packaging/windows/codecs.ps1` passes both paths explicitly to CMake and fails with a clear prerequisite error when either tool is missing.

## CI, artifacts and limitations

Two Windows Server 2025 jobs run side by side. One runs the Swift tests, the
bridge contract check and the WIC CLI checks. The other builds and tests the UI,
compiles the release executables, packages them and exercises the packaged app.
Both set up through `.github/actions/windows-swift`, which caches the Swift
installer and the compiled LibRaw and Little CMS libraries. The cache key holds
`codecs.ps1` with its pinned source checksums, the vendored archive and the MSVC
toolset version, so a change to any of them compiles the libraries again. Inno Setup 6.4.3 installs to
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
are opt-in. These builds are unsigned.
