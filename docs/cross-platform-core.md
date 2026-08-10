# JNL cross-platform core

JNL 0.5 turns `JNLCore` from a source boundary into a core that is compiled and executed on both macOS and Windows.

## Shared now

- Normalized film-aperture geometry and orientation transforms.
- Persistable RGB endpoints, channel gamma, film-base color and confidence metadata.
- Pure RGBA8 automatic aperture/film-base analysis.
- Low-confidence near-full-frame fallback that avoids destructive subject cropping.
- A dependency-free PPM P6 adapter for deterministic file-based verification.
- A `jnl-core-cli` executable with `self-test` and `analyze <image.ppm>` commands.
- Seven Swift Testing unit tests for analysis, geometry, persistence and image-adapter behavior.

The target imports Foundation only. It does not import AppKit, SwiftUI, Core Image or Metal.

## Verified platforms

| Environment | Compiler target | Verification |
| --- | --- | --- |
| macOS 27, Apple silicon | `arm64-apple-macos` | 7 unit tests, CLI self-test and real Nikon NEF integration diagnostics |
| GitHub Windows Server 2022 | `x86_64-unknown-windows-msvc`, Swift 6.3.2 | Windows-only package graph, 7 unit tests and `jnl-core-cli.exe self-test` |

The Windows workflow is defined in `.github/workflows/jnlcore-windows.yml`. It intentionally excludes the AppKit/SwiftUI application target and fails if it appears in the Windows package graph.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`.
- GPU negative-development kernel and Display P3 rendering.
- JPEG/TIFF encoding and the SwiftUI library interface.

## Windows path

1. Add a Windows image adapter for RAW/TIFF decoding into linear RGBA buffers.
2. Port the negative-development kernel to a shared compute implementation and verify it against macOS golden images.
3. Reuse `JNLCore` analysis/persistence models in the Windows library and preview shell.
4. Keep platform-native file pickers, color management and UI while sharing deterministic image decisions.

Windows application support is not yet claimed complete. The 0.5 milestone proves that the shared analysis code and verifier run natively on Windows; RAW decoding, the render kernel and the desktop GUI remain future work.
