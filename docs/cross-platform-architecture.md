# JNL cross-platform architecture (macOS + Windows)

Status: adopted for 0.25.0. This document is the contract every change follows. It
replaces the "Windows technical preview" direction in `windows-preview.md`.

## Goals

1. Windows ships with every feature the macOS app has, not a subset.
2. Each platform looks native and equally polished: macOS keeps SwiftUI with Liquid
   Glass; Windows gets a glass design of the same quality (Windows 11 Mica window
   backdrop plus translucent, blurred "liquid glass" panels over the photo).
3. A feature added on one platform cannot silently miss the other. Shared code is
   written once; per-platform UI is checked by machine.
4. One commit, one `VERSION`, one tag, one CHANGELOG, one GitHub Release carrying
   both platforms, and an update feed for each.

## How this is achieved

Large multi-platform apps do one of two things: one cross-platform UI toolkit for
every OS, or one shared core with a thin native UI per OS, built together by CI from
the same commit. JNL takes the second route because the macOS app must stay native
SwiftUI/Liquid Glass. Everything that is not drawing pixels on screen lives in shared
Swift code that compiles for macOS and Windows.

```
                ┌──────────────────────────── shared Swift (macOS + Windows) ───────────────────────────┐
                │ JNLCore        algorithms: analysis, density development, flat field, dust, grading… │
                │ JNLRender      portable full render pipeline (CPU, multithreaded), encoders' math    │
                │ JNLStudio      app logic: library store, rolls, culling, undo, presets, clipboard,    │
                │                export queue, relinking, persistence, update manifests, control specs,│
                │                commands & shortcuts tables, localization keys                         │
                │ JNLStudioBridge JSON command/event API over JNLStudio + generated TypeScript types   │
                └───────────────────────────────────────────────────────────────────────────────────────┘
        macOS platform layer                                Windows platform layer
        JNLApp: SwiftUI views (Liquid Glass),               JNLWindowsApp: Win32 host (Mica, title bar,
        Core Image/Metal engine (ImagePipeline),            WebView2), WIC/LibRaw decode, WIC encode + ICC,
        AppKit services (panels, alerts, Dock,              shell services (dialogs, drag & drop, taskbar,
        updater)                                            single instance, updater)
                                                            ui/: TypeScript web UI rendered in WebView2,
                                                            talks to JNLStudioBridge in-process
```

### Layer rules

- `JNLCore`, `JNLRender`, `JNLStudio`, `JNLStudioBridge` import only Foundation,
  Observation, Dispatch, Synchronization and each other. No AppKit, SwiftUI,
  CoreImage, Metal, ImageIO, CryptoKit, UniformTypeIdentifiers, Darwin-only APIs or
  WinSDK. Platform behaviour enters through protocols (`StudioImageEngine`,
  `StudioPlatformServices`, decoders/encoders) that each app implements. The one
  exception is low-level file-system primitives (exclusive create, atomic rename,
  file locks, volume checks): they may use `#if canImport(Darwin)` / `#if os(Windows)`
  (Darwin/Glibc/WinSDK) inside a single `PortableFileSystem.swift` in `JNLStudio`.
- `JNLApp` (macOS) and `JNLWindowsApp` (Windows) contain only presentation and
  platform adapters. Business rules, validation, defaults, ranges, naming templates,
  persistence formats, undo grouping and queue state machines belong in shared code.
- When a view needs a rule (a slider's range/default/step/format, which crop ratios
  exist, which shortcut does what, whether a command is enabled), it reads it from a
  shared spec in `JNLStudio` instead of hard-coding it. Both UIs render from the same
  specs, so adding a slider, ratio, preset, film stock, shortcut or export option to
  the spec reaches both platforms.
- Strings come from `Support/Localization/*.lproj/Localizable.strings` on both
  platforms (the Windows UI build converts them to JSON). Never fork wording.
- File formats (`library.json`, `presets.json`, `export-queue.json`, templates, colour
  looks, flat-field profiles) are identical on both platforms. A library written on one
  platform opens on the other (paths are relinked as today).
- `library.json` is always a complete library that any version opens. Between two
  complete files a large library appends its edits to `library.journal`
  (`LibraryJournal`); every line names the checksum of the library it continues, so it
  is ignored once that file has been replaced. A normal quit leaves no journal.

### Rendering

- macOS keeps the Core Image/Metal pipeline (`ImagePipeline`) for speed; its pixels
  must not change because of this work (`scripts/gpu-render-parity.sh`).
- Windows renders with `JNLRender`, a CPU implementation of the same pipeline
  (heal → develop → white balance → tone/levels → temperature/tint → local masks →
  grading → LUT → skin protection → film-edge composite → crop mask → orientation →
  geometry → crop → output colour space), tiled and multithreaded.
- `scripts/portable-render-parity.sh` (macOS) renders the same decoded linear input
  through both pipelines and fails when the difference exceeds the budget
  (mean ΔE00 ≤ 1.0, p99 ≤ 3.0 on every fixture/preset, documented in
  `docs/render-parity.md`). Any change to one pipeline must keep the other within
  budget; that is the rendering sync guarantee.

### Windows UI

- Native Win32 window (Swift + C), Windows 11 Mica (`DWMWA_SYSTEMBACKDROP_TYPE`),
  immersive dark mode, rounded corners, integrated title bar with native caption
  buttons and Snap Layouts. Falls back to a solid backdrop on Windows 10.
- Content is a WebView2 control with a transparent background so Mica shows through.
  UI code is TypeScript in `ui/` (Vite build, assets shipped next to the exe and
  mapped to a virtual host). Glass panels use `backdrop-filter` over the photo, with
  specular rims and depth matching the macOS Liquid Glass hierarchy (sidebar, contact
  sheet, preview with floating glass HUD, inspector with five tabs, sheets, popovers).
- Design bar (owner requirement: the most beautiful and most current Windows UI). The
  base is the newest Windows 11 design language as Microsoft ships it in 2026: Fluent 2
  as implemented by WinUI 3 in the redesigned inbox apps (Photos, Settings, File
  Explorer). Use its exact vocabulary and metrics — Mica / Mica Alt window and title
  areas, Acrylic for flyouts, menus and context menus, Fluent 2 control shapes (4 px
  control radius, 8 px overlay/window radius), elevation shadows, Segoe UI Variable
  type ramp, the current Fluent UI System Icons, system accent colour, Fluent motion
  curves and durations. On top of that base, the photo-facing layers (preview HUD, tool
  palettes, on-canvas controls) are floating liquid glass, matching the macOS Liquid
  Glass hierarchy. Nothing may look like a generic web page or an older Windows (no
  Windows 10 / Metro flatness, no Bootstrap-like controls). Every UI change is judged on
  real Windows 11 screenshots (jiguang-desktop) side by side with current inbox apps
  and with the macOS app, and goes through a dedicated design-critique pass.
- The bridge is in-process: JSON messages through `postMessage`, pixel buffers through
  WebView2 shared buffers (or a custom scheme) — never base64 for previews.
- The same UI runs on macOS for development and tests: `jnl-studio-devhost` (a Swift
  executable using the same `JNLStudioBridge`, with a macOS decoder) serves the UI to
  headless Chromium (Playwright). Agents test and screenshot the Windows UI on a Mac
  without opening windows on the user's screen.

## Keeping the platforms in step (enforced)

1. `parity/features.json` lists every user-facing feature (id, description, where it
   is on macOS, where on Windows, which tests cover it).
2. Each macOS view that provides a feature marks it with `.jnlFeature("<id>")`
   (a no-op modifier) or a `// jnl-feature: <id>` comment; each Windows component marks
   it with `data-feature="<id>"`. `scripts/check-parity.mjs` fails when an id is missing
   on either side, unknown, or has no test reference. It runs in `test-core.sh`, the
   Windows CI and `release-preflight.sh`.
3. `JNLStudioBridge` exports a JSON schema of its commands/events/state; the TypeScript
   types in `ui/src/bridge/generated/` are generated from it and CI fails if they are
   stale. The UI's command handling is exhaustive, so a new command breaks the
   Windows build until it is handled.
4. Shared specs (controls, shortcuts, commands, export options) are consumed by both
   UIs; tests assert both UIs expose every spec entry.
5. Rule for every PR (also in `AGENTS.md`): a user-facing change lands on both
   platforms in the same PR, with `parity/features.json` and both UIs updated; logic
   goes into shared code first.

## Building and releasing

- macOS: `scripts/build-app.sh`, `scripts/package-release.sh` (local, macOS 27).
- Windows: `.github/workflows/windows.yml` on GitHub-hosted Windows runners (free for
  this public repository) builds the UI, the Swift targets, runs the shared and
  Windows tests plus UI tests, packages an installer and a portable zip, and on a
  `v*` tag attaches both to the same draft GitHub Release that `package-release.sh`
  creates.
- `scripts/publish-update.sh` publishes the macOS feed (`negative-lab`) and the
  Windows feed (`negative-lab-windows`) from the same tag, each Ed25519-signed.
- `release-preflight.sh` refuses a release unless both platforms were built from the
  tagged commit and the parity check passes.

## Bridge envelope (Windows UI ⇄ Swift host)

Every message is JSON with `v: 1`.

- UI → host request: `{v, kind: "request", id, method, params}`. `id` is a UUID string.
- host → UI response: `{v, kind: "response", id, ok: true, result}` or
  `{v, kind: "response", id, ok: false, error: {code, message, details?}}`.
- host → UI event: `{v, kind: "event", event, payload}` (e.g. `studio.state`,
  `studio.progress`, `host.themeChanged`, `host.filesDropped`, `host.openRequested`).
- Pixels: the host posts a WebView2 shared buffer with additional data
  `{v, kind: "pixels", bufferId, width, height, rowBytes, format: "rgba8" | "rgba16f",
  colorSpace: "srgb" | "display-p3", purpose, revision}`; the UI releases it after upload.
  Fallback: `https://pixels.jnl.local/<bufferId>` served by `WebResourceRequested`.
- Methods are namespaced: `studio.*` (shared `JNLStudioBridge`, identical on every
  host) and `host.*` (platform shell: file dialogs, reveal in Explorer, open URL, window
  commands, theme/accent, clipboard). The macOS dev host implements the same `host.*`
  set with stubs suitable for tests.
- UI assets are served from the virtual host `https://app.jnl.local/` mapped to
  `<exe dir>/ui`. The dev transport on macOS is a WebSocket at
  `ws://127.0.0.1:<port>/bridge` carrying the same envelopes, with pixel frames sent as
  binary messages: 4-byte little-endian header length, JSON header (the pixels
  object above), then the raw bytes.
