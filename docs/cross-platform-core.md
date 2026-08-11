# JNL cross-platform core

JNL 0.10.0 shares deterministic film analysis, long-strip segmentation, a CPU reference negative developer and reusable development-preset documents, with explicit transfer-function and row-order contracts at every RGBA8 boundary.

## Shared now

- Normalized film-aperture geometry and orientation transforms.
- Reversible manual-aperture overrides with safe minimum extents and explicit image/display coordinate conversion.
- Persistable RGB endpoints, channel gamma, film-base color and confidence metadata.
- Pure RGBA8 automatic aperture/film-base analysis.
- Low-confidence near-full-frame fallback that avoids destructive subject cropping.
- A dependency-free PPM P6 adapter for deterministic file-based verification.
- Explicit linear-sRGB versus encoded-sRGB RGBA8 input contracts.
- Explicit bottom-first versus top-first row-order contracts with bottom-left normalized aperture output.
- A deterministic RGBA8 negative developer mirroring the macOS kernel's inversion, gamma, curve, saturation and sprocket-matte decisions.
- Horizontal/vertical long-strip segmentation with ordered normalized frame rectangles, confidence metadata and safe rejection of flat or ordinary single-frame images.
- Deterministic manual equal-frame geometry for 2–24 frames, leading/trailing/cross insets and inter-frame gaps.
- Versioned `FilmAdjustments`, `DevelopmentPreset` and `DevelopmentPresetDocument` values, including five stable built-in looks and orientation-preserving application semantics.
- A platform-independent preview resizer that bounds analysis and display memory.
- A `jnl-core-cli` executable with `self-test`, `analyze` and `develop` commands.
- Twenty-six shared Swift Testing unit tests for analysis, geometry, long-strip segmentation, persistence, presets, image adapters and golden development pixels.
- A Windows-only WIC adapter that converts built-in or installed-codec formats to straight RGBA8 pixels.
- Windows CLI `analyze-image`/`develop-image` paths and a native Win32 technical-preview shell with developed-image display.

The target imports Foundation only. It does not import AppKit, SwiftUI, Core Image or Metal.

## Verified platforms

| Environment | Compiler target | Verification |
| --- | --- | --- |
| macOS 27, Apple silicon | `arm64-apple-macos` | 26 shared tests, CLI self-test, app build, isolated long-strip/preset UI QA and real Nikon NEF integration diagnostics |
| GitHub Windows Server 2022 | `x86_64-unknown-windows-msvc`, Swift 6.3.2 | 29 tests, WIC fixture, strip/preset-document tests, CLI analysis/development and GDI hidden-window smoke test |

The Windows workflow is defined in `.github/workflows/jnlcore-windows.yml`. It intentionally excludes the AppKit/SwiftUI application target and fails if it appears in the Windows package graph.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`.
- GPU negative-development and post-adjustment rendering in Display P3. Its base development settings now come from JNLCore.
- JPEG/TIFF encoding and the SwiftUI library interface.
- `presets.json` storage, native preset menus and multi-selection orchestration; the underlying schema and application semantics are shared.
- Native long-strip preview, virtual-frame library orchestration and JPEG/TIFF crop export; the strip analysis and equal-frame geometry are shared.

## Windows technical preview

- Native WIC decoding for BMP, JPEG, PNG, GIF, ICO, TIFF, JPEG XR and DDS.
- Optional DNG/camera RAW, HEIF and WebP decoding when the corresponding WIC extension is installed.
- A native file picker and two-column desktop window that display a letterboxed developed image plus JNLCore analysis details.
- Deterministic RGBA-to-BGRA GDI bitmap transfer with an explicit Swift-owned buffer lifecycle.
- No managed library, manual-aperture UI, non-destructive controls or export yet.

## Windows path

1. Reuse `JNLCore` persistence/manual-aperture/preset/strip models in a Windows roll library and contact sheet.
2. Add non-destructive controls around the shared settings and a background rendering queue.
3. Add Windows color management, JPEG/TIFF export and per-roll library storage.
4. Keep platform-native file pickers and UI while sharing deterministic image decisions.

Windows application support is not yet claimed complete. Image input, shared analysis, reference development and native preview now run on Windows; the managed library, controls, export and production desktop GUI remain future work.
