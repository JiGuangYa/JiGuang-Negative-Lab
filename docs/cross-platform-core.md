# JNL cross-platform core

JNL 0.17.0 shares deterministic film analysis, Float32 linear density statistics, two-reference density calibration, versioned flat-field calibration/profile data, legacy-render compatibility, editable long-strip geometry, reusable film-strip/development-preset documents, export recipes with long-edge limits, grouped copy/paste of development settings (`AdjustmentSyncGroups`), regional white balance, radial local masks, skin protection, three-way color grading, Cube LUT sampling and a CPU reference negative developer. Transfer-function and row-order contracts remain explicit at every RGBA8 or linear-Float boundary.

## Shared now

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
- Seventy-one shared Swift Testing unit tests for flat-field calibration/quantization/row order/profile compatibility, density anchors, Float32 precision, color-negative and neutral black-and-white film bases, fallback/legacy JSON behavior, local corrections, export recipes, analysis, color grading/LUTs, film-stock recommendations, editable geometry, long-strip segmentation, strip/development presets, persistence, image adapters and golden development pixels.
- A Windows-only WIC adapter that converts built-in or installed-codec formats to straight RGBA8 pixels.
- Windows CLI `analyze-image`/`develop-image` paths and a native Win32 technical-preview shell with developed-image display.

The target imports Foundation only. It does not import AppKit, SwiftUI, Core Image or Metal, and it builds unchanged on Linux with swift-corelibs-foundation: no `#if canImport` shims or Linux-only test skips are needed.

## Verified platforms

| Environment | Compiler target | Verification |
| --- | --- | --- |
| macOS 27, Apple silicon | `arm64-apple-macos` | 114 shared tests, CLI self-test, headless library-store diagnostics, app build, optional public CC0 diagnostics, synthetic CPU/GPU density and flat-field pipeline contracts, EXIF-orientation and final-sprocket-composite checks |
| GitHub macOS 26 Arm64 | explicit `arm64-apple-macosx15.0`, Swift 6.3.2 | Stable hosted gate for the 114 Foundation-only shared tests and CLI self-test; it does not run the macOS 27 app |
| GitHub `xcode-27` public-preview image | macOS 27 SDK on a macOS 26 host | Compiles and ad-hoc-signs the app; the host cannot execute binaries whose minimum OS is macOS 27 |
| GitHub Windows Server 2022 | `x86_64-unknown-windows-msvc`, Swift 6.3.2 | Workflow target: 117 tests (114 shared + 3 WIC), CLI analysis/development and GDI hidden-window smoke test |
| GitHub `ubuntu-latest`, official `swift:6.3.2-noble` container | `x86_64-unknown-linux-gnu`, Swift 6.3.2, swift-corelibs-foundation | Workflow target and the free hosted gate (`scripts/test-core-linux.sh`): the 114 shared tests, CLI self-test and a PPM `analyze`/`develop` smoke test through Foundation file I/O |
| Ubuntu 24.04 VM on Apple silicon, same container | `aarch64-unknown-linux-gnu` natively and `x86_64-unknown-linux-gnu` under Rosetta, Swift 6.3.2 | The same script, run locally on 2026-10-19: 114 tests, self-test and PPM smoke test pass on both architectures with no compiler warnings |

The workflows are defined in `.github/workflows/jnlcore-linux.yml`, `.github/workflows/jnl-macos.yml` and `.github/workflows/jnlcore-windows.yml`. On Linux and Windows, `Package.swift` leaves out the AppKit/SwiftUI application target; the Windows workflow fails if it appears in the Windows package graph. A full macOS 27 runtime gate (`.github/workflows/jnl-macos27-self-hosted.yml`) can be enabled with the repository variable `JNL_ENABLE_MACOS27_SELF_HOSTED=true` on a runner labelled `self-hosted`, `macOS`, `ARM64`, `jnl-macos27`. This private repository draws on included Actions minutes, so only the Linux gate is on: Linux minutes count ×1, against ×10 for macOS and ×2 for Windows. The macOS and Windows hosted workflows are disabled on GitHub, and their rows above describe what they verify once re-enabled. The Linux gate keeps the shared core checked on a second Foundation implementation and a second CPU architecture between macOS releases. See [releasing.md](releasing.md) for the quota and the self-hosted runner.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`. The 0.17 release diagnostics use pinned public TIFF/PNG fixtures (verified by decoded-pixel digests); they do not claim a real camera-RAW regression run unless `JNL_REAL_RAW_SAMPLE` is explicitly supplied.
- Blank-lightbox reference decoding, roll assignment and Core Image application of a flat-field profile. Windows shares the profile/calibrator contract but does not yet expose the capture/import UI or apply the grid in its preview shell.
- GPU density/legacy negative development, final sprocket/matte compositing, masked three-way grading, Core Image color-cube rendering and post-adjustment rendering in Display P3. Their deterministic references come from JNLCore.
- Interactive Dmin/Dmax source sampling and roll synchronization. The physical reference model and CPU density development are shared, but the Windows preview does not yet expose the complete two-anchor UI.
- Interactive neutral-region picking, radial-mask handles and GPU local-correction orchestration; their models, coordinate contracts and CPU references are shared.
- JPEG/TIFF ICC encoding, persistent background-queue orchestration and the SwiftUI library interface; the queue's `ExportRecipe` payload is shared.
- `presets.json` storage, native preset menus and multi-selection orchestration; the underlying schema and application semantics are shared.
- Native long-strip preview, template-file storage, multi-source virtual-frame orchestration and JPEG/TIFF crop export; strip analysis, arbitrary geometry and template schema are shared.
- Native color wheels, `color-looks.json` storage and multi-selection orchestration; grading math, Cube parsing/sampling, film recommendations and document schemas are shared.

## Windows technical preview

- Native WIC decoding for BMP, JPEG, PNG, GIF, ICO, TIFF, JPEG XR and DDS.
- Optional DNG/camera RAW, HEIF and WebP decoding when the corresponding WIC extension is installed.
- A native file picker and two-column desktop window that display a letterboxed developed image plus JNLCore analysis details.
- Deterministic RGBA-to-BGRA GDI bitmap transfer with an explicit Swift-owned buffer lifecycle.
- Density-domain CPU development and backward-compatible persisted settings are present in the shared core.
- No managed library, two-anchor calibration UI, manual-aperture UI, non-destructive controls or export yet.

## Windows path

1. Reuse `JNLCore` persistence/density-calibration/manual-aperture/preset/strip models in a Windows roll library and contact sheet, then expose Dmin/Dmax sampling without changing the shared schema.
2. Add non-destructive controls around the shared settings and a background rendering queue.
3. Add Windows color management, JPEG/TIFF export and per-roll library storage.
4. Keep platform-native file pickers and UI while sharing deterministic image decisions.

Windows application support is not yet claimed complete. Image input, shared analysis, reference development and native preview now run on Windows; the managed library, controls, export and production desktop GUI remain future work.
