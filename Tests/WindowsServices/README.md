# Windows platform services

## Build and connect

Use a full-history checkout so that the installed app and installer have the
same four-part file version. From the checkout root in a Windows developer
shell, run the following in addition to the UI build in docs/windows.md.

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File packaging/windows/codecs.ps1
pwsh -NoProfile -ExecutionPolicy Bypass -File packaging/windows/resources.ps1
swift build
swift test
swift build -c release
pwsh -NoProfile -ExecutionPolicy Bypass -File packaging/windows/package.ps1
```

Run codecs.ps1 before the first build and after codec upgrades. The script
uses MSVC x64, verifies source archives before extraction and writes to
.build/windows/codecs. Regenerate resources after each commit.

The host needs SwiftPM dependencies on JNLWindowsImage and JNLWindowsUpdate.
Run image operations on a worker. Each synchronous call owns its native
objects on that thread. Start with the asset's ordinary RenderRequest fields,
including the saved analysis, virtual frame, orientation adjustments, LUT,
repairs, roll reference and flat field.

```swift
let (source, tags) = try WindowsImageDecoder.decode(
    url: asset.url, maxDimension: limit, rawSourceOrientation: asset.rawSourceOrientation)
var request = RenderRequest(source: source, adjustments: asset.adjustments,
                            isConverted: asset.isConverted, analysis: asset.filmAnalysis)
WindowsImageDecoder.configure(&request, for: asset.url, metadata: tags,
    rawSourceOrientation: asset.rawSourceOrientation, preview: limit != nil)
request.sourceCrop = asset.sourceCrop
request.sourceAssetID = asset.sourceAssetID
request.colorLook = colorLook?.cube
request.flatField = flatFieldProfile
request.rollReference = rollDensityReference
let written = try WindowsImageEncoder.export(request, to: stagingURL, recipe: recipe,
    metadata: metadata, version: version, sourceURL: asset.url)
```

Use `metadata(for:)` for header-only reads. Use `.sensor` on import and pass
through nil for legacy RAW assets. For a draft of a virtual frame, account
for the crop when selecting the decode limit. Pass nil for native detail
and export. The one-argument decode overload is the 8-bit CLI interface.
Keep the queue's exclusive staging, cleanup and publication. False means the
file was saved without the requested metadata. Pass the original URL for
JPEG to carry camera EXIF (including camera and lens serials) independently
of the catalog XMP switch, as on macOS. GPS and opaque MakerNote records
are excluded. PNG has a separate
`png(_:to:bitDepth:colorSpace:metadata:version:)` entry point. The shared
recipe currently has JPEG and TIFF cases. Crops, geometry, auto-framing and
resizes can determine the final height only after rendering. These cases
spool bands to a temporary file, then read them in bounded strips.

For updates, retain the host and controller on the main actor. Use distinct
per-user staging and partial-download directories. The controller removes
its staging directory on startup. Progress is delivered on a worker.
Use the installed executable URL and PE build number. Pass nil as the build
if updates are disabled.

```swift
let verifier = WindowsUpdateVerifier()
let transport = WindowsUpdateTransport(cache: partials, progress: reportProgress)
let host = WindowsUpdateHost(app: executable, transport: transport, verifier: verifier,
                             notice: showNotice, confirm: confirmRestart, quit: quit)
let controller = UpdateController(host: host, verifier: verifier,
    feedURL: WindowsUpdateVerifier.feedURL, updatesDirectory: staging,
    currentVersion: version, currentBuild: build)
controller.isBusy = isBusy
```

Call `start()` for periodic checks, `checkForUpdates()` for a user check
and `restartToUpdate()` for an explicit restart. Call
`host.installOnQuit(controller)` when the workspace has finished saving.
The quit callback should close cleanly. Relaunch the installed exe yourself
only when its Boolean argument is true (already superseded). Otherwise
Inno waits on the host PID and handles relaunch. Portable installations get
a portable notice. Show failures through the notice callback.

On the release Mac, `node packaging/windows/feed.mjs path/to/Setup.exe output-dir [notes.txt]`
checks the adjacent .sha256 file and version resource, signs locally using
the existing Mac Keychain signer, and writes the installer and update.json.
There is no upload step. The Windows feed uses the Mac manifest plus a
sha256 hex digest. Only the transport adapter sees the original .exe name.
The controller uses a digest-based .zip cache key to satisfy its existing
path validator. No ZIP is extracted.

## Reproduce the comparisons

Use isolated JNL paths and a fresh output directory. On both machines run
`node Tests/WindowsServices/fetch-raw.mjs` to verify or populate the
ignored CC0 sample cache. On Windows run the following after the release build.

```powershell
$bin = swift build -c release --show-bin-path
& "$bin/jnl-codec-check.exe" Tests/WindowsServices/Fixtures "$env:TEMP/measurements"
& "$bin/jnl-codec-check.exe" Tests/.fixture-cache/e "$env:TEMP/measurements" --raw
& "$bin/jnl-codec-check.exe" Tests/WindowsServices/Fixtures "$env:TEMP/large" --large
```

Copy only the measurements directory to the Mac and run the comparisons.

```sh
Tests/WindowsServices/compare.sh compare Tests/WindowsServices/Fixtures measurements
Tests/WindowsServices/compare.sh raw Tests/.fixture-cache/e measurements
```

* Each scan and export is compared pixel by pixel in CIEDE2000. ImageIO
  checks depth, ICC, TIFF compression, rating and colour label. PNG uses
  the equivalent lossless TIFF recipe on the Mac. Optional codecs require
  the corresponding Windows extension. For identity-matrix GBR AVIF the
  reference is ImageIO's CGImage. The Metal CIImage URL path on macOS
  27.3 interprets this fixture differently.
* RAW comparisons use 128 by 96 area averages at native resolution, before
  and after running the default density development independently on both
  platforms. The second measurement averages **after** 16-bit Display P3
  rendering and linearization. The samples are positive camera scenes.
  The first four scenes were used for calibration. The eight newer
  [RAW samples and results](../../docs/windows.md#raw-comparison) extend
  coverage to six more camera formats and phone and scanner DNGs. The
  diagnostic checks native and 800 px decodes and reports the whole set
  before failing if any comparison exceeds mean 2.0 or p99 6.0.
* The four residual sensor matrices were measured from aligned 16 by 16
  linear means, excluding deep shadows and clipped channels, using
  luminance-weighted robust least squares with a black offset. The two
  Canon profiles also correct saturated blue/cyan and yellow chroma and
  use the measured white limit for zero extended dynamic range. Other
  models use LibRaw matrices and a common +0.2 EV baseline. DNG uses its
  declared baseline when available. Monochrome scans use unity white
  balance and default to 0 EV. LibRaw supplies no automatic lens
  profile stage. No lens compensation is applied on top of a flat field.
* The synthetic DNG exercises a non-centered active crop, portrait EXIF,
  legacy coordinates and half-size preview. `RawLinearLevelsTests` turns
  this DNG into known sensor patches, including one- and three-channel
  LinearRaw strips. It checks both crop axes at reduced size, exposure,
  white balance, matrix mixing, sensor clipping and the legacy window.
  `DNGPreviewRevisionTests` covers the import boundary, queue and cache.
  The other synthetic files are
  generated with `compare.sh fixtures`, ImageIO, cwebp and FFmpeg.

## Test the updater offline

The CI-only verification script runs the stage checks against 127.0.0.1.
For a console lifecycle test use a dedicated Windows test profile with no
JNL installation, a previous installer and the current release package.
Run `Tests/WindowsServices/lifecycle.ps1 -Previous <older-setup.exe>` inside
the interactive test harness. It uses the shared GUI lock, a unique temporary
install directory, isolated catalog paths and a one-use Ed25519 key.
The probe installer uses the real application in hidden self-test mode at
relaunch. It also exercises the unmodified shipping installer and silent
uninstall. Repeat with `-Action quit` to run the unmodified installer as
the signed update and verify that no instance is relaunched. No production
feed or signing key is involved.
