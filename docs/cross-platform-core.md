# JNL cross-platform core

JNL 0.7 keeps the deterministic analysis core shared and adds the first native Windows image-input and desktop-shell layer around it.

## Shared now

- Normalized film-aperture geometry and orientation transforms.
- Reversible manual-aperture overrides with safe minimum extents and explicit image/display coordinate conversion.
- Persistable RGB endpoints, channel gamma, film-base color and confidence metadata.
- Pure RGBA8 automatic aperture/film-base analysis.
- Low-confidence near-full-frame fallback that avoids destructive subject cropping.
- A dependency-free PPM P6 adapter for deterministic file-based verification.
- A `jnl-core-cli` executable with `self-test` and `analyze <image.ppm>` commands.
- Ten shared Swift Testing unit tests for analysis, automatic/manual geometry, legacy persistence and image-adapter behavior.
- A Windows-only WIC adapter that converts built-in or installed-codec formats to straight RGBA8 pixels.
- A Windows CLI `analyze-image` path and a native Win32 technical-preview shell.

The target imports Foundation only. It does not import AppKit, SwiftUI, Core Image or Metal.

## Verified platforms

| Environment | Compiler target | Verification |
| --- | --- | --- |
| macOS 27, Apple silicon | `arm64-apple-macos` | 10 shared tests, CLI self-test and real Nikon NEF integration diagnostics |
| GitHub Windows Server 2022 | `x86_64-unknown-windows-msvc`, Swift 6.3.2 | 13 tests, WIC pixel fixture, CLI image analysis and hidden native-window smoke test |

The Windows workflow is defined in `.github/workflows/jnlcore-windows.yml`. It intentionally excludes the AppKit/SwiftUI application target and fails if it appears in the Windows package graph.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`.
- GPU negative-development kernel and Display P3 rendering.
- JPEG/TIFF encoding and the SwiftUI library interface.

## Windows technical preview

- Native WIC decoding for BMP, JPEG, PNG, GIF, ICO, TIFF, JPEG XR and DDS.
- Optional DNG/camera RAW, HEIF and WebP decoding when the corresponding WIC extension is installed.
- A native file picker and desktop window that report JNLCore aperture, confidence, sample counts and RGB endpoints.
- No negative-development preview, managed library, non-destructive controls or export yet.

## Windows path

1. Port the negative-development kernel to a shared compute implementation and verify it against macOS golden images.
2. Add image preview and reuse `JNLCore` persistence/manual-aperture models in the Windows library shell.
3. Add Windows color management, JPEG/TIFF export and per-roll library storage.
4. Keep platform-native file pickers and UI while sharing deterministic image decisions.

Windows application support is not yet claimed complete. Image input, shared analysis and a native shell now run on Windows; the render kernel, managed library and production desktop GUI remain future work.
