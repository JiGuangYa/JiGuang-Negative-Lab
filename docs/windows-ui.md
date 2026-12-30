# The Windows interface

The Windows workspace lives in `ui/`. It renders inside the Win32 WebView2 window described in the [architecture contract](cross-platform-architecture.md). A packaged launch uses the shared Swift Studio. The browser mock keeps its fixtures, edits and export jobs in memory for the lifetime of the page.

## Running the workspace

Use Node 22 or newer and the pnpm version pinned in `ui/package.json`. Run these commands from the repository root.

```sh
cd ui
pnpm install --frozen-lockfile
pnpm dev
```

The Vite server binds to loopback. The browser demo defaults to Simplified Chinese. Open the URL printed by Vite with `?mock=1&lang=en&theme=light` for the English light appearance. A plain browser without a host uses the mock by default. Reloading resets the fixture.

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
| `zoom`, `color`, `crop`, `mask`, `settings`, `export`, `queue`, `split`, `palette` | With explicit `mock=1`, open the named review scene on launch. Use one scene per session. |
| `damaged`, `locked`, `unsaved`, `warning` | Exercise recovery from backup or a fresh library, another instance's lock, save failure or the backup warning. |
| `paused`, `fail`, `slow` | Hold new jobs until Resume, fail the first export for retry, or take eight seconds per job. |
| `update`, `current`, `invalid` | Show a staged update on launch, or make Check for Updates return current or invalid signature. |
| `missingLUT`, `pickerError` | Start with an unresolved look reference or make the next picker operation fail. |

On the first roll, frame 2 advertises an infrared channel. Frames 6–10 show a chart, a six-frame scan, a blank lightbox, an offline file and a degraded preview. Use the third roll for monochrome. Drag files into the workspace or import to create a new roll. The mock uses the names to select synthetic exposures. Its picker supplies fixture names. It never decodes local scans. Preset export offers the current mock preset as a browser download.

The renderer in `src/mock/render.ts` decodes ten locally bundled [CC0 photographs](../Support/ThirdPartyNotices.md#windows-mock-negatives) once per scene and builds film frames with sprockets and grain on an OffscreenCanvas. The six-exposure strip uses distinct photographs. It synthesizes negative values, then inverts them and approximates the edits. Sampling, chart statistics, flat fields, LUTs, dust detection, healing and perspective are simulations. Export jobs snapshot the selected assets and recipes and exercise progress, cancellation and failures. They do not encode files. Recovery, reveal and updates also simulate their results. No production library, update feed or defaults are needed. Use the Swift render parity suite for color accuracy.

## Window and materials

The Windows workspace uses one [48 DIP title bar](https://learn.microsoft.com/windows/apps/design/basics/titlebar-design). Keep `data-jnl-titlebar` on the header and `data-feature="shell.menu"` on its navigation child. Interactive elements opt out of dragging. The host reserves 148 DIPs at the trailing edge and clips its WebView parent around the real caption buttons and resize strip. Fullscreen releases the inset. At smaller widths the toolbar keeps the commands and drops secondary labels. If the menus and commands still cannot fit together, the commands move as a group below the title row. The search hint follows the available space and text size.

`CJNLWindowsShell` requests `DWMSBT_MAINWINDOW` for the single-document workspace. The title bar and library share that Mica layer. WebView2 starts transparent and the shell paints the system color or matching solid base if material is unavailable. The caption uses the full DWM frame extension and the client begins at the upper window edge. A failed native maximize hit test retains the system caption. Normal windows follow monitor DPI changes. The smoke review can independently scale WebView2 while reserving the physical DWM buttons.

The [token dictionary](../ui/src/design/tokens.css) maps [WinUI resources](https://github.com/microsoft/microsoft-ui-xaml/tree/main/controls/dev/CommonStyles) and [Gallery brushes](https://github.com/microsoft/WinUI-Gallery/blob/main/WinUIGallery/Samples/Color/brushes.json) to CSS. [Shared styles](../ui/src/design/fluent.css) supply button states, fields, focus, material and motion. CSS modules lay out the individual panes. The [Windows type ramp](https://learn.microsoft.com/windows/apps/design/signature-experiences/typography) uses Segoe UI Variable with automatic optical sizing and Microsoft YaHei UI fallback, 12 px captions, 14 px body and strong, 20 px subtitles and 28 px titles. The UI bundles individual 16 and 20 grid Fluent UI System Icons from the pinned package. Numeric edits use tabular figures.

| Surface | Treatment |
| --- | --- |
| Navigation and caption | Transparent over native Mica. Selected navigation uses a moving accent indicator, a subtle fill and a filled icon. A browser uses the solid base. |
| Contact sheet and inspector | Layer fill, 8 px cards, 1 px strokes, overlay scroll thumbs and a neutral photo stage. Thin inset shadows compensate for rasterization scale. |
| Inputs | 32 px regular controls with 4 px corners, accent focus baseline, ComboBox, paired Slider and NumberBox, ToggleSwitch and SelectorBar. ComboBox uses Chromium's customizable top-layer picker so the form, keyboard and type-ahead behavior stay native to WebView2. |
| Flyouts and dialogs | In-app Acrylic simulated with a tinted 30 px blur and 125% saturation. Menus, the palette and sheets use [Fluent elevation](https://fluent2.microsoft.design/elevation/). Smoke starts below the native title bar. Dialogs retain modal semantics, focus handling and Escape. |
| Image controls | One Acrylic command bar with 8 px corners, 4 px buttons, a 1 px stroke and separators between its groups. It takes two or three rows on a narrow stage. Cancel and Done wrap together. Comparison labels sit above the entire bar, with notices above the labels. File names and readings use small Acrylic labels. Crop grips are solid. The filmstrip navigation and count lie on the strip without a plate. |

The [Windows material guidance](https://learn.microsoft.com/windows/apps/design/signature-experiences/materials) informs the base and transient layers. The Acrylic over the photo is dense enough to stay readable on bright and dark pictures alike. During pan, zoom and range drags it turns opaque.

The host resolves the system accent from UISettings (AccentLight2 on dark, AccentDark1 on light), with DWM colorization and system highlight fallbacks. It sends appearance, accent, high contrast and accessibility preferences over the existing `host.themeChanged` event. The client preserves hue and adjusts luminance for readability. High contrast uses opaque fills, forced colors restore system controls, and reduced transparency turns off blur. Focus uses a double stroke. [Windows timing and easing](https://learn.microsoft.com/windows/apps/design/motion/timing-and-easing) guide the 167/250 ms transitions. The controls over the photo enter in 333 ms. Reduced motion suppresses transitions and animations.

## Real Windows design review

Each numbered round used a packaged release build on Windows 11 Pro build 26320, Radeon RX 6750 XT and WebView2 160.0.4443.27. Each included the same Develop scene in both themes at all three scales. The comparison set was Microsoft's [Photos gallery, viewer and editor](https://blogs.windows.com/windowsexperience/2026/10/15/meet-the-new-photos-app-on-windows-11/), the [WinUI Gallery card, geometry, type and dialog illustrations](https://github.com/microsoft/WinUI-Gallery/tree/main/WinUIGallery/Assets/Design) and JNL's [dark](../qa/implementation-v0.17.0-liquid-glass-dark.png) and [light](../qa/implementation-v0.17.0-liquid-glass-light.png) Mac references.

1. **Baseline with photographs, `0b18e2c`.** The separate caption, menu and command rows pushed the image down. Light mode retained a near-black stage. Browser select arrows, heavy slider thumbs and the scroll gutter distracted from the scan. The caption probe reported the system caption. The captures succeeded, but closing the external review process still logged failure. A trial relying on caption bounds left a black band and lost the buttons. Extending the full frame and removing the one-pixel top offset recovered the native maximize target. The review now distinguishes a ready window closed by the capture helper from an early exit.
2. **Integrated row and Fluent controls, `afe7c8e`.** The single row, inset inspector cards and light stage brought the layout closer to Photos. At 100% and 125%, the last menu label collided with the sidebar toggle. English sidebar actions crowded each other. The floating controls lacked the local contrast of the Mac HUD. The next pass reserved the navigation width, made low-priority labels responsive, added bilingual caption tests and sampled luminance behind each HUD group.
3. **Adaptive glass and navigation, `8c9eabe`.** The menu cleared the first command at every scale. The 100% caption still clipped the search hint. Adjacent rating stars merged in dense rows and the filmstrip counter could wrap. The next pass collapsed the import label where needed, spaced the stars, used a count with one star in tight cells, kept the counter on one line and added eyedroppers to both density actions. Dialog actions now follow Gallery order with equal-width primary and cancel buttons.
4. **Spacing and accessibility, `c8b4b59`.** The full Chinese search hint fit, frame numbers and ratings remained distinct, and the new pane landmarks exposed the keyboard separators. Additional Settings and Export captures showed a bright rectangular patch where the native caption buttons interrupted the dimmed title row. The next change moved the Smoke boundary to the bottom of the entire caption.
5. **Composition check, `4fdb316`.** Repeated the scale matrix and reviewed the revised modal boundary, command palette, split sheet, queue and on-image controls. See the [curated window captures](../qa/windows-ui/README.md) and [capture procedure](../scripts/windows/capture-window/README.md).

**What the captures establish.** The tool creates a Windows.Graphics.Capture item for the verified JNL HWND only. The six final shell reports identify the integrated caption and Mica. DWM and the window procedure both returned `HTMAXBUTTON` (9). No pointer hover or flyout was automated. The monitor stayed at 120 DPI. The review varied WebView2 rasterization and outer dimensions, so the native buttons remained at the console DPI. A physical monitor transition and the first frame of startup were not measured.

On the original [dark zoom](../qa/windows-ui/zoom-125-dark.webp) PNG, transparent caption and sidebar points sampled RGB (31, 34, 26), (29, 34, 27) and (31, 33, 27), all with alpha 255. The capture includes the spatially varying native backdrop. Other frames show the solid inactive Mica base (#202020 or #f3f3f3). The script uses SWP_NOACTIVATE and does not force active tint. Mica For Everyone and Windhawk were installed, so stock Windows frame styling in their absence remains unverified.

6. **Without liquid glass, 0.37.1.** Rounds 1 to 5 imitated the Mac over the photo: four capsules with a specular rim, strong saturation and springs. They looked foreign next to the Fluent panes. One Acrylic command bar replaced them, in the preview, the comparison, the lightbox and on the second display.

## Packaged Studio review with real scans

These captures show the staged Swift application on the Windows 11 laptop (Ryzen AI 7 350, RTX 5060, WebView2 160.0.4443.27). The process attached to a disposable library and opened actual files through the Windows decoders. Each WebP contains the JNL window captured by Windows.Graphics.Capture. Both sides of each pair use the same scale, language, appearance, width and compression settings. The first column predates the UI changes in this review.

| Workflow | Before | After |
| --- | --- | --- |
| Empty library, 100% | [Separate empty panes](windows-ui/empty-before.webp) | [One import target](windows-ui/empty-after.webp) |
| Two adjacent frames in a roll of 36, 100% | [Selection and status](windows-ui/multi-before.webp) | [Selection in both views](windows-ui/multi-after.webp) |
| 1971.ARW during decode, 125% | [Empty canvas](windows-ui/raw-before.webp) | [File and progress](windows-ui/raw-after.webp) |
| Archive export, 125% | [Queue at enqueue](windows-ui/queue-before.webp) | [Running TIFF job](windows-ui/queue-after.webp) |

### Findings and decisions

1. **First import and a full roll, `0f770d7`.** The contact sheet repeated the empty workspace action. An empty library now keeps the sidebar and uses the full stage for a film illustration and import guidance. The contact sheet and inspector appear with the first roll. A file drag outlines the drop area. The import and decode bars remain indeterminate because Studio does not send file counts during folder expansion or decode percentages.
2. **English and spatial edits, `ec5d6fb`.** The search hint was cut short, the crop histogram lost its data and a status message covered the floating tools. Short hints now follow the available field width. During spatial editing the histogram can use the displayed canvas sample. Status messages sit above the actual height of the controls, including when they wrap. Preset summaries reserve space so clearing the active preset during a drag keeps the slider in place.
3. **Mixed roll and services, `ed201b5`.** Four RAWs made the load interval and native URL escaping apparent. Thumbnails indicate work until their own raster arrives. The queue separates the destination from the recipe, shows activity per running job and keeps the batch count visible. Readable paths preserve UNC hosts and literal percent signs. Explorer actions retain the original bridge value. The About sheet now distinguishes the packaged app from a browser demo. An empty read-only library presents one recovery action.
4. **Contrast and errors, `a20205a`.** Nested dialogs blended together on black and the count could break after the slash. Contrast mode adds an opaque stroke. Counts stay together while long names and failure details wrap. A failed preview offers a retry after the alert closes. Shift+F10 opens a frame or roll menu. Home and End navigate tabs. Top-layer tips clear modal scroll boundaries. The split sheet uses constant-width outlines and marks the active frame with the system accent.
5. **Fast edits and recovery, `3783d7c`.** A drag just after changing aspect could reuse the previous crop before the next Studio snapshot. Keep the requested aspect through the start of the drag. A pointer release starts refinement without waiting through the quiet period used for continuous input. In the 36-frame capture a newly opened filmstrip scrolled past a neighboring selected frame. Wait for the first nonzero viewport measurement.
6. **Catalogs and confirmations, `d670f25`.** Verified simultaneous selection in the contact sheet and filmstrip, export and reimport of a named preset, and the split template and replacement prompts. English single-frame removal text and generated preset summaries needed separate treatment. Packaged Studio follows the Windows UI language, using Simplified Chinese for Chinese and English otherwise. Known formatted Studio messages use the paired catalogs. Unrecognized native diagnostics remain verbatim.
7. **Quit and resume, `cf20978`.** With the queue path still unwritable, a last save attempt put an additional error dialog on top of the unsaved-changes prompt. Display the write error inside the confirmation so the cause and both choices stay visible. The test cancels with one Escape, restores the destination and resumes the queue.
8. **First file drag, `7bef979`.** At 100% the centered drop hint covered half the welcome heading because the sidebar offsets the stage. The heading now becomes the drop instruction for the duration of the drag. A populated workspace retains the floating hint. The window outline stays visible in both cases.
9. **High contrast drag, `f4f3535`.** The selection fill is solid in high contrast and obscured the drop instruction. A real border with a transparent center keeps the instruction visible when Windows suppresses shadows or the app uses its own contrast palette.

The review used dark and light appearances at 100%, 125% and 150% WebView rasterization, plus the in-app contrast theme. The laptop remained at 168 DPI. The integrated caption reported Mica and both DWM and client hit tests returned `HTMAXBUTTON` (9). The system accent resolved to `#d2a6fe` on dark and `#5f1efb` on light. Mica For Everyone and Windhawk were installed. Actual Snap flyout hover, a physical monitor change, OS contrast switching and an unmodified Windows frame were outside this capture method.

The generated six-frame strip was assigned five automatic frames at 97% confidence. Check boundaries before committing a split. Selecting six manually produced six children. Replacing the layout with four left four persisted children and kept the source. The infrared fixture produced 17 enabled infrared repairs. These results exercise the shared analysis as shipped.

### Repeating the review

Use an isolated Windows test session with the [packaged app](windows.md) and the [window capture tool](../scripts/windows/capture-window/README.md). The generator needs Node, Swift and the pinned [Pillow wheel](../Support/ThirdPartyNotices.md#windows-mock-negatives). Use a fresh test root and run from the checkout.

```powershell
$root = Join-Path $env:TEMP ('jnl-review-' + [guid]::NewGuid())
New-Item -ItemType Directory $root | Out-Null
python Tests\WindowsServices\negatives.py "$root\scans"
cmd /c scripts\windows\capture-window\build.cmd
powershell -NoProfile -ExecutionPolicy Bypass -File ui\e2e-real\windows.ps1 $root 125 light matrix en
```

The [generator](../Tests/WindowsServices/negatives.py) compiles the same [C-41 simulation](../Tests/JNLCoreTests/Support/SimulatedC41Film.swift) used by the core tests. It cycles ten CC0 scenes through three stocks and six exposure offsets, writes 16-bit TIFFs and creates separate strip, infrared, flat-field and 24-patch chart fixtures. The mixed roll uses the four SHA-256-checked originals from [raw.json](../Tests/WindowsServices/raw.json). Generated scans and captures stay outside the application.

The [CDP review](../ui/e2e-real/review.spec.ts) accepts `library`, `tools`, `scans`, `services`, `dialogs` or `banners` for individual passes. `matrix` runs all workflows at the given scale and checks the inventory against the DOM of passing tests. Omitting all arguments after the root runs the regular laptop suite. The harness assigns fresh paths for all six stores, a unique defaults suite and a private WebView profile per session. It records PNGs under `windows/<scale>-<theme>` in the test root. Save a pass before reusing its scale and theme. Only the isolated CDP launch with `--devtools`, `JNL_E2E=1` and a defaults suite can override scale and review language in the real app.

Feature counts measure reachability. Workflow assertions separately check actions, persistence, exported files and recovery. A directory at the test queue path produces a real write failure. A persisted failed job exercises retry. The test supplies file picker answers and a drag payload through the harness. The Windows updater remains disabled in isolation. The banner pass replays offline update fields on a real Studio snapshot in CDP and cancels at the restart prompt. The devhost exercises the shared update controller with its offline provider.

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

Playwright starts its own loopback server on port 4186. Run its suites sequentially. The performance probes sample 125 animation frames on a 5,000-frame roll with tracing disabled. They check distinct viewport transforms and exposure feedback during a held drag. They measure interaction cadence independently of how quickly the mock renderer completes a negative. Run them alone with `pnpm exec playwright test performance.spec.ts`. The accessibility tests run axe with its default rules on both themes, the workspace, filmstrip, zoom, color, crop, mask, onboarding, settings, export, queue, split, command palette and update. The screenshot suite also runs axe after each of its 72 frames, including the read-only shortcuts list. Separate tests cover keyboard paging, forced colors, reduced motion, ComboBox dismissal and keyboard navigation. See [the visual review](../qa/windows-ui/README.md) for the capture matrix.

When adding a control, add a dotted ID, titles, both `file#symbol` references, applicable platform equivalent and test paths to [the inventory](../parity/features.json). Put a literal `data-feature="…"` on the corresponding Windows element or component. Extend `e2e/parity.spec.ts` to reach it, and test behavior in a workflow or unit test. The live check observes inserted nodes and changing markers, including transient controls. The static checker validates paths, symbols, markers and test references. Add the same ID with a `// jnl-feature: id` comment at the implementing macOS code. Strict mode checks both platforms.

Use `t(key)` for text. Reuse the shared catalog where possible. Add Windows keys under `windows.` in both `Support/Localization/*.lproj/Localizable.strings` files. The build step validates matching keys and placeholder counts before generating the ignored `src/messages.json`. Source strings and the pnpm lockfile are tracked. Build products and full-resolution QA output are ignored.
