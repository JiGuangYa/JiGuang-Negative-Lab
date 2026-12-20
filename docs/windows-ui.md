# JNL Glass on Windows

The Windows workspace lives in `ui/`. It renders inside the Win32 WebView2 window described in the [architecture contract](cross-platform-architecture.md). A packaged launch uses the shared Swift Studio. The browser mock keeps its fixtures, edits and export jobs in memory for the lifetime of the page.

## Running the workspace

Use Node 22 or newer and the pnpm version pinned in `ui/package.json`. Run these commands from the repository root.

```sh
cd ui
pnpm install --frozen-lockfile
pnpm dev
```

The Vite server binds to loopback. The default language is Simplified Chinese. Open the URL printed by Vite with `?mock=1&lang=en&theme=light` for the English light appearance. A plain browser without a host uses the mock by default. Reloading resets the fixture.

`pnpm build` emits `ui/dist/index.html`, the application icon and relative hashed assets including the worker. The shell maps the **contents** of this directory to `https://app.jnl.local/`. Serve it over that secure origin or loopback for workers and UUID generation. The bundle has no remote fonts, icon requests or runtime package downloads.

### Real Studio on macOS

Run `scripts/fetch-public-fixtures.sh` once to cache the verified public scans.
Build the macOS-only development host and pass it a loopback port and optional
image paths. With Vite running, visit its URL with `?port=54087`.

```sh
nice -n 10 swift build -c release --product jnl-devhost
.build/release/jnl-devhost 54087 Tests/.fixture-cache/KodakEktar100GrainScan04-960.png
```

The host accepts one browser at a time from an HTTP localhost or 127.0.0.1
origin. It opens the supplied files on the first ready event. It uses ImageIO,
JNLRender and the same Swift bridge as Windows, with a temporary library and
a unique defaults suite by default. Reuse an isolated set of [storage
overrides](windows.md#storage-and-isolation) for persistence across launches.
The shell adapters simulate the clipboard and omit OS-level window actions.

### Real-host workflows

On macOS, build the release devhost and cache the fixtures first. On Windows,
package the release executable first. From `ui`, run the following command.

```sh
pnpm exec playwright test -c e2e-real/playwright.config.ts
```

The suite creates isolated files under `JNL_TEST_ROOT` or the system temporary
directory. It launches a headless browser and Vite on port 4297 on macOS,
or attaches over loopback CDP to the actual WebView2 app on Windows. It tests
launch paths, relinking, edits, calibration, queue output, split frames,
undo/redo, persisted settings and recovery. The Windows harness uses
`--devtools`, `JNL_E2E=1`, `JNL_E2E_PORT` and a unique `JNL_DEFAULTS_SUITE`.
Only in isolated test mode does `JNL_E2E_PICKERS` supply a FIFO per dialog
kind, for example `{"import":[["C:\\fixtures\\scan.bmp"]],"folder":[["C:\\out"]]}`.
An empty answer array for one call simulates cancellation.

On macOS, run the entire suite with
`JNL_FEATURE_COVERAGE=1 pnpm exec playwright test -c e2e-real/playwright.config.ts`
to check that every inventory ID reaches the DOM during a passing workflow.
This measures reachability. The individual tests check behavior and files.
Two devhost cases explicitly request isolated providers via `JNL_E2E_PROVIDER`.
The infrared case pairs an ImageIO scan with a generated channel. The update
case exercises the shared controller with an offline manifest and a three-byte
archive, recording installation and restart requests as files. Neither
provider is linked into a shipping app. Real scanner and installer integration
must also be checked with the Windows platform codecs and updater.

Set `JNL_LATENCY=1` on the physical Windows workstation to include the 24 MP
exposure-drag test. It measures from the input timestamp through canvas upload,
the next animation frame and the following animation frame as a proxy for a
paint. The limits are 50 ms p95 for that last measure and 300 ms for each
settled standard preview. Panel scanout is outside this measurement.

### Mock scenarios

Combine flags with `&`. Except for the value-bearing options in the first two rows, the presence of a flag enables it.

| Query | Result |
| --- | --- |
| `mock=1`, `port=54087` | Force the mock, or select the loopback WebSocket transport in a browser without WebView2. Omit `mock` for WebSocket development. |
| `lang=en`, `theme=light` | English strings and a light mock session. Settings also offers system appearance and high contrast. |
| `empty`, `large`, `strip` | Start with no rolls, 5,000 frames in the first roll, or the bottom filmstrip visible. |
| `damaged`, `locked`, `unsaved`, `warning` | Exercise recovery from backup or a fresh library, another instance's lock, save failure or the backup warning. |
| `paused`, `fail`, `slow` | Hold new jobs until Resume, fail the first export for retry, or take eight seconds per job. |
| `update`, `current`, `invalid` | Show a staged update on launch, or make Check for Updates return current or invalid signature. |
| `missingLUT`, `pickerError` | Start with an unresolved look reference or make the next picker operation fail. |

On the first roll, frame 2 advertises an infrared channel. Frames 6–10 show a chart, a six-frame scan, a blank lightbox, an offline file and a degraded preview. Use the third roll for monochrome. Drag files into the workspace or import to create a new roll. The mock uses the names to select synthetic exposures. Its picker supplies fixture names. It never decodes local scans. Preset export offers the current mock preset as a browser download.

The renderer in `src/mock/render.ts` draws deterministic artwork, sprockets and grain on an OffscreenCanvas. It synthesizes negative values, then inverts them and approximates the edits. Sampling, chart statistics, flat fields, LUTs, dust detection, healing and perspective are simulations. Export jobs snapshot the selected assets and recipes and exercise progress, cancellation and failures. They do not encode files. Recovery, reveal and updates also simulate their results. No production library, update feed or defaults are needed. Use the Swift render parity suite for color accuracy.

## Window and materials

`src/design/glass.css` defines theme variables. CSS Modules scope the layout of each workspace area. The WebView2 document leaves the window transparent so the host supplies Mica or its solid fallback. Headless Chromium gets a tinted, low-frequency background. The photo stage stays neutral in both themes.

C1 owns caption buttons, the hit-test regions and Snap Layouts. Keep `data-jnl-titlebar` on the title row and `data-feature="shell.menu"` on its direct navigation child. The host injects caption padding for the integrated bar, excludes interactive controls from dragging and removes duplicate branding with a standard caption.

| Level | Use | Dark / light blur | Radius | Edge and elevation |
| --- | --- | --- | --- | --- |
| Pane | Library and inspector | 12 / 12 px | 12 px | Quiet tinted surface, one-pixel inner hairline |
| Raised | Fields, controls and segmented selections | 18 / 18 px on raised surfaces | 7 px | Higher tint and a short contact shadow |
| Floating | HUD, menus, notices and progress | 32 / 26 px | 16 px | 165% saturation, masked gradient rim, inset edge and layered shadow |
| Overlay | Modal sheets and confirmations | 44 / 38 px | 20 px | 150% saturation, brighter upper rim and wide shadow over a dimmed workspace |

Each level uses `--<level>`, `--<level>-blur`, `--<level>-shadow` and `--<level>-radius`. The shared `--rim` gradient traces the floating and overlay edges with a one-pixel cutout. Supporting engines use continuous corners. The design uses a 4 px spacing grid, 12 px captions, 14 px body text and 20 px dialog headings. Segoe UI Variable and Microsoft YaHei UI are preferred on Windows. Fluent UI System Icons are imported individually and bundled locally. See [third-party notices](../Support/ThirdPartyNotices.md).

Dark is the default. The shell sends accent, dark mode, high contrast and accessibility preferences through `host.themeChanged`. The accent is adjusted toward white or black when needed for legibility on a selected pane. High contrast uses opaque surfaces, explicit edges and a yellow accent. System forced colors use system surfaces and native range controls. Reduced transparency removes the translucent tints and blur. Reduced motion turns off transitions and animations. Keyboard focus has a two-tone outline. Sheets use the browser's modal dialog semantics. Menus keep keyboard selection within the popup and restore focus on dismissal.

## Input and layout

The menu bar and Ctrl+K palette expose commands from `src/commands.ts`. Ctrl+/ opens the complete key list. The Mac Command and Option modifiers map to Ctrl and Alt. Ctrl+Alt+S, Ctrl+Alt+W and Ctrl+Alt+M cover the Mac Control–Command shortcuts for the sidebar, neutral white balance and a new radial mask. Ctrl+Y and Ctrl+Shift+Z both redo. The workspace ignores text entry, IME composition and shortcuts inside a modal.

| Interaction | Result |
| --- | --- |
| Ctrl-click / Shift-click | Toggle a frame or extend the selection from its anchor |
| Left, Right, Home, End, optionally with Shift | Navigate or extend a range |
| 0–5, 6–9, P or period | Rate, toggle red/yellow/green/blue labels, toggle favorite |
| Z or double-click, Ctrl+Alt+0, backslash | Toggle fit and 2×, view actual pixels, compare original |
| R, X, Enter | Start crop, change its orientation, finish |
| Q, brackets, Delete | Heal, change brush size, remove the selected spot while healing |
| Ctrl+Shift+C / V, Ctrl+Alt+Shift+V | Copy, reuse the last paste groups or choose groups |
| Ctrl+Shift+N, Ctrl+period | Batch convert and cancel |
| Ctrl+Shift+E / J | Configure export or inspect the background queue |

`src/design/Controls.tsx` provides shared buttons, toggles, sliders, wheels, pickers, tabs, ratings, labels and popup primitives. Double-clicking a slider restores its default. Shift or Alt gives tenth steps with arrows or a slower drag. The numeric field applies on Enter or blur. Brush radii use logarithmic tracks. Arrow keys resize focused separators and move between tabs.

The contact sheet and filmstrip share a virtualized component. It mounts the visible rows and a small overscan, then requests pixels after scrolling settles. The inspector shows Develop, Color, Local, Frame and Info. Flat-field management is in Frame. The preview and split sheet share normalized coordinate helpers in `Geometry.tsx`. Source points use a lower-left origin. The SVG overlay maps pointer coordinates through its inverse screen transform.

## Integration contract

- `src/main.tsx` connects to WebView2 when present. Without forced mock mode it sends `studio.hello`. An explicit `capabilities.studio: false` from the bootstrap host selects the in-memory Studio. Host theme, badge, close and ready messages still reach the native window. Startup failures surface as errors. After the initial render and two animation frames, the client emits `{v:1, kind:"event", event:"ui.ready", payload:{}}`. The host can then deliver theme and pending open requests.
- `src/bridge/client.ts` implements version 1 UUID requests, response errors, typed event listeners and cancellation by request ID. `src/bridge/transports.ts` accepts WebView2 messages, shared buffers or a loopback socket at `ws://127.0.0.1:<port>/bridge`. Socket pixels use a four-byte little-endian JSON header length, UTF-8 header and pixel bytes. The URL fallback reads `https://pixels.jnl.local/<bufferId>`.
- Pixel headers carry purpose, revision, format, color space, width, height and row stride. The canvas upload repacks padded rows and handles RGBA8 and RGBA16F ImageData. Shared buffers are released in a finally block after synchronous upload, including stale or rejected frames. Each purpose accepts only the newest revision. Cancellation also aborts pending URL fetches.
- `studio.state` supplies the initial snapshot and later state events. `studio.command` carries the discriminated command union. `studio.preview` requests a surface by asset ID, quality limit and optional normalized source region. Purpose `preview` provides the editable surface, `detail` a source rectangle, `thumb…` a finished oriented thumbnail and `split…` the original strip. A preview request receives a normal response plus its binary pixels. `studio.cancel` carries the superseded request ID.
- `node scripts/generate-bridge.mjs` reads the Swift Codable declarations and runs `jnl-bridge-gen` for the shared controls, commands, options and shortcuts. It writes `src/bridge/generated/{schema.json,studio.ts,spec.ts}`. Edit the Swift sources and regenerate. Dates count seconds from the Swift reference date, UUIDs are strings and omitted optionals represent nil. An adjustment patch uses `clear` for explicit nil assignments. Presentation helpers live in `src/bridge/helpers.ts`.
- `src/store.ts` mirrors the snapshot with selector subscriptions using `useSyncExternalStore`. Keep selected values referentially stable. Asset and roll indexes are rebuilt when rolls change. Real grouped edits send an ordered command and draft request without waiting for a state event. The mock coalesces edits per animation frame. One gesture ID makes one undo step. Pan and zoom transform local layers. Motion temporarily strengthens HUD tint and disables blur for 140 ms. A settled zoom requests the visible detail region after 180 ms when the base texture is insufficient.

## Verification and feature changes

```sh
cd ui
pnpm install --frozen-lockfile
pnpm exec playwright install chromium
pnpm typecheck && pnpm test && pnpm build && pnpm e2e && pnpm screenshots
cd ..
node scripts/check-parity.mjs --strict
node scripts/generate-bridge.mjs --check
```

Playwright starts its own loopback server on port 4186. Run its suites sequentially. The performance probe logs frame cadence and checks distinct transforms with tracing disabled. Timing varies with the compositor and machine load. The accessibility test uses axe on the workspace and settings. See [the visual review](../qa/windows-ui/README.md) for the capture matrix.

When adding a control, add a dotted ID, titles, both `file#symbol` references, applicable platform equivalent and test paths to [the inventory](../parity/features.json). Put a literal `data-feature="…"` on the corresponding Windows element or component. Extend `e2e/parity.spec.ts` to reach it, and test behavior in a workflow or unit test. The live check observes inserted nodes and changing markers, including transient controls. The static checker validates paths, symbols, markers and test references. Add the same ID with a `// jnl-feature: id` comment at the implementing macOS code. Strict mode checks both platforms.

Use `t(key)` for text. Reuse the shared catalog where possible. Add Windows keys under `windows.` in both `Support/Localization/*.lproj/Localizable.strings` files. The build step validates matching keys and placeholder counts before generating the ignored `src/messages.json`. Source strings and the pnpm lockfile are tracked. Build products and full-resolution QA output are ignored.
