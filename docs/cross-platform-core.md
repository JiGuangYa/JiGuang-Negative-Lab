# JNL cross-platform core

JNL shares deterministic film analysis, Float32 linear density statistics, two-reference density calibration, versioned flat-field calibration/profile data, legacy-render compatibility, editable long-strip geometry, reusable film-strip/development-preset documents, export recipes with long-edge limits, grouped copy/paste of development settings (`AdjustmentSyncGroups`), regional white balance, radial local masks, skin protection, three-way color grading, Cube LUT sampling, aspect-ratio crops (`FrameCrop`), dust and scratch repair with automatic source picking and infrared/visible dust detection (`HealSpot`, `HealSpotRenderer`, `HealSourceFinder`, `DustDetector`) and a CPU reference negative developer. Transfer-function and row-order contracts remain explicit at every RGBA8 or linear-Float boundary.

## Shared now

### JNLStudio

`JNLStudio` is a SwiftPM library on both app platforms. It depends only on
`JNLCore`. Its package-visible API is intended for hosts and the bridge in this
package. The Windows graph never includes `JNLApp`.

- `LibraryStore` owns rolls, virtual frames, RAW orientation, selection, sort and
  filtering, culling, undo grouping, clipboard and selective paste, editing and
  sampling, strip templates, density references, flat fields, presets and looks.
  Pass pointer locations in fitted preview coordinates for sampling and drag
  operations. `HealCanvas` resolves zoom-dependent hit targets and brush strokes.
- The store runs preview and zoom requests, resolves original files and relinks
  offline rolls. It manages the export queue from naming and snapshots through
  cancellation, crash recovery and final publication. Catalog, side-file, backup
  and queue formats are unchanged.
- `LibraryWriter` serializes checkpoints and flushes. `PortableFileSystem.swift`
  isolates the OS calls for file identity, writer locks, exclusive staging,
  publication and ownership markers. Windows uses a sibling lock with
  `LockFileEx`, `CREATE_NEW`, and a same-volume `MoveFileExW` without replacement.
  On volumes with named streams, an export carries its job UUID for recovery.
  On volumes without markers the queue preserves existing files and uses a new
  name if it cannot prove ownership.
- `LibraryStore(platform:makeEngine:)` asks for independent interactive, export
  and detail engines. Implement `StudioImageEngine` with a Sendable renderer and
  wrap its raster in `StudioImage(width:height:storage:)`. Only the host unwraps
  the payload. Import and relinking use the same `StudioSourceReader` algorithms.
  `StudioPlatformServices` supplies storage locations, defaults, semantic
  prompts, native panels, file and URL actions, notifications and badge updates.
  Keep a strong reference to `StudioUndoHistory` or the host undo manager and
  assign it to the store's weak `undoManager`.
- Resolve `store.adjustmentControls` against the active frame for dynamic ranges,
  formats, reset and enablement. Both control and command title keys resolve
  through `Support/Localization/*.lproj/Localizable.strings`.
  Use `StudioOptions` for ordered choices and
  `FilmStripSplitState` for the split sheet. `store.commands` includes dynamic
  menu entries. Call `title(for:source:)`, `canPerform(_:source:)` and
  `perform(_:source:)` with the same context. The host handles window and
  settings actions. `ShortcutSpec` and `routeShortcut` share keyboard routing.
- `UpdateController` handles scheduling, feed responses, manifest and build
  checks, verification and restart state. The host implements transport,
  `UpdateSignatureVerifying`, installation and dialogs. Only a
  `VerifiedUpdateArchive` can be staged.

### JNLCore

- Normalized film-aperture geometry and orientation transforms.
- Reversible manual-aperture overrides with safe minimum extents and explicit image/display coordinate conversion.
- Persistable legacy RGB endpoints, channel gamma, film-base color and confidence metadata.
- A versioned `NegativeConversionMethod` contract: new adjustments default to `densityV1`, while documents written before 0.15 resolve to `adaptiveLegacy` so existing libraries retain their prior render.
- Persistable linear-RGB Dmin film-base and Dmax maximum-density references, with optional source-space markers that are stripped before cross-frame reuse.
- Robust `LinearDensityAnalyzer` statistics from interleaved Float32 linear RGBA, including sub-8-bit signal preservation, non-finite rejection, color-negative/neutral-film base filtering and joint bright/dense pixel selection.
- Verified film borders: only when an aperture was detected, out-of-aperture pixels count as clear base per image side that is flat and brighter than everything inside the picture (a small hole/leak population excepted), outside the edge ring and well above holder black; only sides agreeing with the brightest are pooled. Otherwise the statistics record a `frameHighlight` estimate. `RollDensityReference` combines at least two agreeing verified borders of a roll with the same flat-field revision and `DensityScanSession` for borderless frames, and `DensityDevelopmentProfile.filmBaseOrigin` reports manual / border / roll / frame-estimate provenance. `NegativeDevelopmentSettings.rollDensityReference` lets the CPU reference reproduce roll-based renders.
- Chroma-aware automatic Dmax: a large coloured densest region is replaced, by a bounded step, with an equally dense measured highlight of another chroma only when that chroma appears at shadow and highlight levels clearly more often than its own (`DensityMaximumSource`); frames without a border run this check against the roll base supplied at analysis time.
- A versioned `FlatFieldProfile` in post-decode linear sRGB, containing a compact bottom-first Int16 log2-gain grid, source dimensions/aspect compatibility, diagnostics and an explicit render revision.
- A platform-independent `FlatFieldCalibrator` that robustly estimates each grid cell, replaces only isolated outliers and uses a separate low-pass texture diagnostic without flattening genuine falloff. It rejects insufficient/clipped/textured references and caps compensation at 2 EV. The profile is portable; decoding and GPU application remain platform work.
- A `DensityDevelopmentProfile` that evaluates relative optical density with `log10`, validates per-channel density range, applies a guarded neutral-preserving 3×3 crosstalk matrix and maps normalized density through a deterministic exponential paper curve.
- Pure RGBA8 automatic aperture/film-base analysis.
- Low-confidence near-full-frame fallback that avoids destructive subject cropping.
- A dependency-free PPM P6 adapter for deterministic file-based verification.
- Explicit linear-sRGB versus encoded-sRGB RGBA8 input contracts.
- Explicit bottom-first versus top-first row-order contracts with bottom-left normalized aperture output.
- A deterministic RGBA8 CPU developer for density-domain conversion and the 0.14 adaptive-legacy path. The macOS GPU path uses the same resolved density references and paper-curve parameters.
- Horizontal/vertical long-strip segmentation with ordered normalized frame rectangles, confidence metadata and safe rejection of flat or ordinary single-frame images.
- Deterministic manual equal-frame geometry for 2–24 frames, leading/trailing/cross insets and inter-frame gaps.
- Safe arbitrary left/top/right/bottom frame-edge movement with minimum extents, neighbour collision prevention and deterministic reading-order reindexing.
- Versioned `FilmStripTemplate` and `FilmStripTemplateDocument` values plus stable built-in 35mm/120 layouts.
- Versioned `FilmAdjustments`, `DevelopmentPreset` and `DevelopmentPresetDocument` values, including five stable built-in looks and orientation-preserving application semantics.
- Luminance-aware shadows/midtones/highlights color grading with a stable hue vector and platform-independent pixel reference.
- Strict 3D `.cube` parsing, DOMAIN_MIN/MAX normalization, red-fastest grid storage and deterministic trilinear sampling.
- Twelve stable color/B&W film-stock recommendations and portable adjustment values.
- Versioned `ColorLook` and `ColorLookDocument` values so applications can store one LUT grid and lightweight per-photo references.
- A normalized `ExportRecipe` contract for JPEG/TIFF, 8/16-bit depth, sRGB/Display P3/Adobe RGB (1998), JPEG quality and filename suffixes.
- Persistable regional white-balance samples, up to eight feathered radial masks and deterministic skin-protection blending in extended linear sRGB.
- Source/aperture/display coordinate mappers that round-trip spatial edits through crop, rotation and horizontal flip while keeping sprocket borders outside local effects.
- A platform-independent preview resizer that bounds analysis and display memory.
- A `jnl-core-cli` executable with `self-test`, `analyze` and `develop` commands.
- Shared Swift Testing unit tests for flat-field calibration/quantization/row order/profile compatibility, density anchors, Float32 precision, color-negative and neutral black-and-white film bases, fallback/legacy JSON behavior, local corrections, export recipes, analysis, color grading/LUTs, film-stock recommendations, editable geometry, long-strip segmentation, strip/development presets, persistence, image adapters and golden development pixels.
- A Windows-only WIC adapter that converts built-in or installed-codec formats to straight RGBA8 pixels.
- Windows CLI `analyze-image`/`develop-image` paths and a native Win32 technical-preview shell with developed-image display.

The portable targets use Foundation, Observation, Dispatch and Synchronization.
Only the filesystem adapter imports Darwin, WinSDK or Glibc. Neither portable
target requires AppKit, SwiftUI, Core Image, ImageIO, CryptoKit or Metal.

## Verified platforms

| Environment | Compiler target | Verification |
| --- | --- | --- |
| macOS 27, Apple silicon | `arm64-apple-macos` | Core and Studio tests, CLI self-test, headless library-store diagnostics, app build, optional public CC0 diagnostics, synthetic CPU/GPU density and flat-field pipeline contracts, EXIF-orientation and final-sprocket-composite checks |
| GitHub macOS 26 Arm64 | explicit `arm64-apple-macosx15.0`, Swift 6.3.2 | Stable hosted gate for the staged portable package and CLI self-test without the macOS 27 app |
| GitHub `xcode-27` image | macOS 27 SDK | Runs headless store diagnostics against the host OS, then compiles and ad-hoc-signs the macOS 27 app |
| GitHub Windows Server 2022 | `x86_64-unknown-windows-msvc`, Swift 6.3.2 | Core, Studio and WIC tests, CLI analysis/development and GDI hidden-window smoke test |

The gates live in [jnl-macos.yml](../.github/workflows/jnl-macos.yml) and
[windows.yml](../.github/workflows/windows.yml). Run `swift test --filter JNLStudioTests`
for isolated store tests with a deterministic engine, fake dialogs and an offline
update host. On macOS, `./scripts/test-core.sh --shared-only --deployment-target 15.0`
stages the shared targets and tests. Run `./scripts/test-core.sh --store-only`
to repeat the hosted store check against the native engine and undo manager.
It builds the same `Tests/JNLStoreDiagnostics.swift` executable as the full
`./scripts/test-core.sh` run without rebuilding the portable test package.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`. The 0.17 release diagnostics use pinned public TIFF/PNG fixtures (verified by decoded-pixel digests); they do not claim a real camera-RAW regression run unless `JNL_REAL_RAW_SAMPLE` is explicitly supplied.
- Blank-lightbox reference decoding and Core Image application of a flat-field profile. Windows shares the profile/calibrator contract but does not yet expose the capture/import UI or apply the grid in its preview shell.
- GPU density/legacy negative development, final sprocket/matte compositing, masked three-way grading, Core Image color-cube rendering and post-adjustment rendering in Display P3. The custom kernels are precompiled `[[stitchable]]` Metal Core Image functions (`Sources/JNLApp/Kernels/JNLKernels.ci.metal`); their deterministic references come from JNLCore.
- `CoreImageStudioEngine` adapts `ImagePipeline` for decoding, native pixel sampling, dust detection, preview and detail rendering, JPEG/TIFF ICC encoding and metadata. Its raster retains the original CGImage and lazily creates the NSImage.
- SwiftUI and Liquid Glass layouts, native gestures and focus, color wheels and overlays, AppKit panels, UndoManager and system notifications.
- URLSession transport, CryptoKit signature verification and macOS application staging, replacement and relaunch. Localization resources stay under `Support/Localization`.

## Windows technical preview

- Native WIC decoding for BMP, JPEG, PNG, GIF, ICO, TIFF, JPEG XR and DDS.
- Optional DNG/camera RAW, HEIF and WebP decoding when the corresponding WIC extension is installed.
- A native file picker and two-column desktop window that display a letterboxed developed image plus JNLCore analysis details.
- Deterministic RGBA-to-BGRA GDI bitmap transfer with an explicit Swift-owned buffer lifecycle.
- Density-domain CPU development and backward-compatible persisted settings are present in the shared core.
- No managed library, two-anchor calibration UI, manual-aperture UI, non-destructive controls or export yet.

## Windows path

The technical preview above predates the shared store. The production Windows
host can supply its own renderer and platform services and expose `JNLStudio`
through the bridge described in [the architecture contract](cross-platform-architecture.md).
The portable tests exercise the actual store, filesystem and queue. They do not
verify a native Windows renderer or desktop interface.
