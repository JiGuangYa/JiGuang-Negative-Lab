# JNL cross-platform core

JNL 0.4 introduces `JNLCore`, the first package target intended to compile on both macOS and Windows.

## Shared now

- Normalized film-aperture geometry and orientation transforms.
- Persistable RGB endpoints, channel gamma, film-base color and confidence metadata.
- Pure RGBA8 automatic aperture/film-base analysis.
- Low-confidence near-full-frame fallback that avoids destructive subject cropping.

The target imports Foundation only. It does not import AppKit, SwiftUI, Core Image or Metal.

## Still macOS-specific

- RAW decoding through `CIRAWFilter`.
- GPU negative-development kernel and Display P3 rendering.
- JPEG/TIFF encoding and the SwiftUI library interface.

## Windows path

1. Add a Windows image adapter for RAW/TIFF decoding into linear RGBA buffers.
2. Port the negative-development kernel to a shared compute implementation and verify it against macOS golden images.
3. Reuse `JNLCore` analysis/persistence models in the Windows library and preview shell.
4. Keep platform-native file pickers, color management and UI while sharing deterministic image decisions.

Windows support is not yet claimed complete. The 0.4 milestone establishes and tests the first platform-neutral boundary rather than wrapping the macOS UI in a web view.
