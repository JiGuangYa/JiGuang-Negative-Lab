# Working on JiGuang Negative Lab

Rules for everyone who changes this repository, people and coding agents alike.
The binding technical contract is [docs/cross-platform-architecture.md](docs/cross-platform-architecture.md);
this file is the short version plus the house rules.

## One product, two platforms

JNL ships on macOS and Windows from one commit, one version, one tag and one GitHub
Release. A change that only one platform gets is a regression on the other.

- **Shared first.** Library, editing, undo, export queue, update logic and every option
  list live in the shared Swift modules (`JNLCore`, `JNLStudio`, `JNLRender`,
  `JNLStudioBridge`). Platform code only presents them: SwiftUI on macOS
  (`Sources/JNLApp`), the Win32 host (`Sources/JNLWindowsApp`) and the web UI (`ui/`)
  on Windows.
- **Both platforms in the same PR.** A user-facing change lands on macOS and Windows in
  the same pull request. Add or update its entry in `parity/features.json`, mark it on
  macOS (`.jnlFeature("id")` or `// jnl-feature: id`) and on Windows
  (`data-feature="id"`), and reference a test.
- **Generated contract.** The TypeScript types in `ui/src/bridge/generated/` come from the
  Swift bridge types. Never edit them by hand; rerun the generator.
- **Gates.** `node scripts/check-parity.mjs --strict` must pass. It runs in
  `scripts/test-core.sh`, the Windows workflow and `scripts/release-preflight.sh`.

## Pixels

- The macOS Core Image/Metal pipeline (`ImagePipeline.swift`, `Kernels/`) is the colour
  reference. Changes to it are deliberate and called out in the PR;
  `scripts/gpu-render-parity.sh --baseline <ref>` shows what moved.
- The portable renderer used on Windows must stay within the parity budget against it
  (mean ΔE00 ≤ 1.0, p99 ≤ 3.0): `scripts/portable-render-parity.sh`. A rendering change
  updates both renderers in the same PR.

## Design bar

- macOS: native macOS 27 SwiftUI with Liquid Glass, system semantic colours.
- Windows: the newest Windows 11 design as Microsoft ships it in its redesigned inbox
  apps (Fluent 2 / WinUI 3 metrics, Mica, Acrylic, Segoe UI Variable, Fluent UI System
  Icons, system accent colour, Fluent motion), also for the layers over the photo.
  Liquid Glass belongs to macOS. Nothing may look like a generic web page.
- UI work is judged on real screenshots of the app window, never on mockups. Capture only
  the app's own window, never the desktop or other apps.

## Verify before you push

macOS:

```bash
nice -n 10 swift build && nice -n 10 swift test
./scripts/test-core.sh
./scripts/gpu-render-parity.sh --baseline <base ref>
./scripts/portable-render-parity.sh
./scripts/build-app.sh release
(cd ui && pnpm install --frozen-lockfile && pnpm typecheck && pnpm test && pnpm build && pnpm e2e)
node scripts/check-parity.mjs --strict
```

Windows (PowerShell 7): `packaging/windows/codecs.ps1`, `packaging/windows/resources.ps1`,
`swift build`, `swift test`,
`swift build -c release`, `packaging/windows/package.ps1`, `packaging/windows/verify.ps1`.
The `JNL Windows` workflow runs all of this on every push and pull request.

## House rules

- Tests and diagnostics never touch a real library. Point every `JNL_*` variable
  (`JNL_LIBRARY_PATH`, `JNL_PRESETS_PATH`, `JNL_FILM_STRIP_TEMPLATES_PATH`,
  `JNL_SCAN_RIGS_PATH`, `JNL_COLOR_LOOKS_PATH`, `JNL_SMART_ALBUMS_PATH`, `JNL_PHOTO_ALBUMS_PATH`, `JNL_EXPORT_QUEUE_PATH`, `JNL_EXPORT_DESTINATION_PATH`,
  `JNL_DEFAULTS_SUITE`) at a temporary folder.
- Do not bump `VERSION` or the CHANGELOG release header outside a release. Describe
  changes under `## Unreleased` at the top of `CHANGELOG.md` (Simplified Chinese, like
  the rest of it); user-visible text goes into both `Support/Localization` tables.
- Commit messages are English conventional commits without attribution trailers.
- Third-party code, fonts, icons, images and tools are pinned by version and checksum and
  listed in `Support/ThirdPartyNotices.md` with their licence.
- Releasing and publishing updates follow [docs/releasing.md](docs/releasing.md) only.
  Nothing else uploads to the update server.
