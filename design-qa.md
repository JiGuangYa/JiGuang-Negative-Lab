# JNL macOS 0.18.0 Dust Removal and Crop QA

## Evidence

- Heal brush, spot and hair stroke with the selected-spot panel: `qa/implementation-v0.18.0-heal-brush.png`
- Infrared dust removal on the CC0 Ektar scan (180 cyan spots inside the aperture): `qa/implementation-v0.18.0-infrared-dust.png`
- Crop editor (3:2 after a corner drag, thirds grid, size label): `qa/implementation-v0.18.0-crop-editor.png`
- Crop with sprockets kept (border-tone mask, film edge intact): `qa/implementation-v0.18.0-crop-film-edge.png`
- Crop with sprockets off (cut 3:2 output): `qa/implementation-v0.18.0-crop-output.png`
- Selective paste with the opt-in 裁剪 and 除尘点 groups: `qa/implementation-v0.18.0-selective-paste-crop-dust.png`
- State: isolated QA library (`JNL_*_PATH` + `JNL_DEFAULTS_SUITE=com.jiguang.negative-lab.qa-heal-crop`) with a synthetic 16-bit negative built from the CC0 ColorChecker scene with the diagnostics' density model (28 dust specks, a hair, a scratch, sprocket rebate) and the CC0 Ektar IR scan. Driven with synthetic clicks, drags and keys on macOS 27.2 at 1440 × 900 points.

## Findings

- Interaction: Q enters heal mode, a click heals the speck under it, a drag along the hair heals it as one stroke, 自动检测 / 红外除尘 add reviewable spots and keep the tool open, R opens the crop editor on the whole aperture-only picture, 3:2 and a corner drag keep the ratio, ⏎ finishes.
- Issues found and fixed during QA: a processor-kernel patch composited source-over smeared across the whole frame (now blended through a rectangle mask, with a pixel diagnostic); Core Image hands the heal processor the whole frame, so only the cluster is now copied (301 spots add ~0.27 s to a 4000 px export); the visible-light detector marked text, texture and patch gaps (now only small, compact, isolated specks); the source handle's filled dot looked like dust (now a crosshair); stroke outlines showed join lines (now a layered union outline); the heal chip clipped its 完成 button; the crop matte left a one-pixel seam at a fractional aperture edge.
- Review follow-up (headless, no foreground use): all spots now heal in one processor pass with one mask blend (300 spots on a 4000 px PNG: +0.20 s → +0.045 s per preview/thumbnail/export); reducing non-RAW previews before conversion was tried and rejected because it shifts preview tone in textured areas (the ColorChecker ground-truth diagnostic failed). Long infrared hairs are split into strokes instead of truncated and measured by their real width; infrared that shows the picture (silver black-and-white film) is refused; visible-light finds are proposals until applied; [ / ] size only the brush.
- Known limits: visible-light detection on the synthetic scene found 17 of the 20 specks inside the detected aperture, plus five marks on small picture details, so its finds are proposals (orange, dashed) for review; with keystone, a crop drawn on the aperture-only picture appears as a slightly non-rectangular window when sprockets are kept, because the full scan is warped as a whole.

# JNL macOS 0.17.0 Liquid Glass QA

## Evidence

- Dark workspace: `qa/implementation-v0.17.0-liquid-glass-dark.png`
- Light workspace: `qa/implementation-v0.17.0-liquid-glass-light.png`
- Inspector pages (显影/色彩/局部/画幅/信息): `qa/implementation-v0.17.0-inspector-tabs.png`
- Histogram on top of the inspector: `qa/implementation-v0.17.0-histogram.png`
- Selective paste sheet and Settings window: `qa/implementation-v0.17.0-selective-paste-settings.png`
- State: isolated QA library (`JNL_*_PATH` + `JNL_DEFAULTS_SUITE`) with six CC0-derived synthetic negatives built with the diagnostics' density model (`base / (1 + 9 × positive)` in linear sRGB) plus the CC0 Ektar scan; frame 001 converted, rated four stars. Captured at 1440 × 900 points on macOS 27.2, system accent purple.

## Findings

- Structure: the custom hidden-title-bar layout is replaced by a native three-column `NavigationSplitView`, a native inspector column and a unified Liquid Glass toolbar. Toolbar items group into glass capsules with fixed spacers; search lives in the toolbar. The four-region composition of earlier releases (sources, contact sheet, preview, inspector) is preserved.
- Interaction (driven with synthetic events against the running app): ← → navigation, 0–5 ratings, 6–9 labels, ⌘Z/⇧⌘Z, ⇧⌘C/⌥⇧⌘V selective paste, ⇧⌘E → Return export into the queue (file written), ⇧⌘H histogram, inspector tab switching, split sheet, Settings and the empty first-run library.
- Issues found and fixed during QA: keyboard focus rings duplicating the selection ring on grid cells; previous/next placed beside the collection title (moved into the preview HUD); the content column cannot be collapsed programmatically on macOS, so the planned focus mode was removed; ⌥⌘H/⌥⌘W/⌥⌘M collided with system Hide Others / Close All / Minimize All; replacing the sidebar command group had removed Show/Hide Sidebar.
- Appearance: dark is the default; light and follow-system resolve every color through system semantic colors and the user's accent. The preview surround stays neutral in both.
- Known limits: the preview surround and synthetic test negatives are not a color-accuracy reference; real camera-RAW behavior is still only claimed when `JNL_REAL_RAW_SAMPLE` diagnostics are run.

# JNL macOS 0.15.0 Design QA

## Evidence

- Source visual truth: `/Users/jiguang/.codex/generated_images/019fe9e3-af72-7763-90ce-c912aea94052/exec-daf83031-1e82-41a6-932b-369f3342590d.png`
- Implementation screenshot: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.3.0.png`
- Original-comparison screenshot: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.3.0-original-compare.png`
- Rotation screenshot: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.3.0-rotated.png`
- Trash screenshot: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.3.0-trash.png`
- Normalized implementation: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.3.0-normalized.png`
- Full-view comparison: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/reference-vs-implementation-v0.3.0.png`
- v0.4 analysis inspector: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.4.0-analysis.png`
- v0.4 boundary overlay: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.4.0-boundary.png`
- v0.9 persisted preset inspector: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.9.0-preset-persistence.png`
- v0.9 36-frame preset selection: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.9.0-preset-multiselect.png`
- v0.12 film-stock profile inspector: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.12.0-color-profile.png`
- v0.12 three-way wheels and active LUT: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.12.0-color-lab.png`
- v0.12 live wheel drag: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.12.0-color-wheel-drag.png`
- v0.12 restart persistence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.12.0-color-persistence.png`
- v0.13 color-managed export settings: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.13.0-export-settings.png`
- v0.13 persistent export queue: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.13.0-export-queue.png`
- v0.14 regional white balance and persisted mask controls: `qa/implementation-v0.14.0-white-balance.png`
- v0.14 radial mask geometry and controls: `qa/implementation-v0.14.0-local-controls.png`
- v0.15 density method and two-anchor inspector: `qa/implementation-v0.15.0-density.png`
- v0.15 public-fixture catalog and fixed checksums: `Tests/Fixtures/manifest.json`
- v0.15 density CPU/GPU, Float32 and final-sprocket diagnostics: `Tests/JNLCoreDiagnostics.swift`
- v0.3/v0.4 same-state regression: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/v0.3-vs-v0.4-analysis.png`
- Focused inspector comparison: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/focused-inspector-comparison-v0.2.0.png`
- Source pixels: 1487 × 1058 at 1×.
- Implementation viewport: 1195 × 850 logical points at 2×; the window content is 2390 × 1700 pixels inside the captured shadow.
- Density normalization: window content cropped and downsampled to 1487 × 1058 before the side-by-side comparison.
- Historical visual-baseline state: dark appearance, `胶卷 001`, 36 linked NEF assets, frame 001 selected, converted, favorited, rated five stars, sprockets preserved, histogram collapsed. The 0.15 release gate no longer requires those private NEFs.

## Findings

No actionable P0, P1, or P2 differences remain in the final comparison.

- Typography: native SF system typography preserves the source hierarchy and small-control density. Dynamic filenames and camera metadata truncate safely instead of colliding. The implementation uses slightly larger inspector text than the generated mock to preserve macOS legibility; accepted as native-platform behavior.
- Spacing and layout rhythm: the four-region structure, 4-column contact sheet, preview, inspector, toolbar, and bottom filmstrip match the selected composition after viewport normalization. Dividers, padding, radii, and panel hierarchy are consistent.
- Colors and tokens: charcoal panels, translucent Liquid Glass controls, blue primary actions, green success state, muted labels, and white/colored slider treatments match the source intent.
- Image quality and assets: the historical comparison used a 6048 × 4032 NEF and remains useful only as earlier visual evidence. The 0.15 release diagnostics instead use a pinned CC0 Kodak Ektar 100 16-bit negative scan, plus a pinned CC0 ColorChecker scene for deterministic synthetic-negative truth. This release does not claim that a real camera-RAW regression was run. The app icon is a rasterized, MIT-licensed source asset, not a code-drawn placeholder.
- Copy and content: labels are coherent in Simplified Chinese and reflect the working JNL pipeline. Runtime camera/film content differs from the mock because it is sourced from the real file.
- Icons and affordances: SF Symbols are consistent with native macOS controls; selected, success, disabled, rating, favorite, toggle, and glass-button states are visible.
- Accessibility and interaction: the contact sheet and filmstrip use semantic buttons; primary controls remain keyboard/Accessibility reachable. Single, Command-toggle, Shift-range, Select All, batch conversion, batch reset, batch export, and error states were exercised in the running app.
- Responsive behavior: the selected target is represented at a 1195 × 850 logical viewport on the current MacBook while maintaining the source's 1487:1058 aspect. Window minimum size is 1100 × 720; the contact sheet remains four columns at the target state, preview controls collapse to a compact zoom row when needed, and the inspector remains fully visible.

## Focused Region Review

The inspector was compared separately because full-view text and slider spacing were too small to judge precisely. The focused evidence confirms matching metadata hierarchy, conversion CTA, tonal controls, white-balance gradients, and sprocket section. The implementation's optional RGB histogram is collapsed in the target state and can be toggled from the toolbar.

## Comparison History

### Pass 1 — blocked

- Earlier findings: `[P0]` contact sheet incorrectly showed 0 assets because whitespace activated the search filter; `[P1]` the first conversion clipped to a cyan/white result.
- Evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/history-pass-1-empty-and-clipped.png`.
- Fixes: normalized the search query and cleared transient search state at bootstrap; replaced film-base division with per-channel low/high/midtone analysis in perceptual space.
- Post-fix evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/history-pass-2-conversion.png`.

### Pass 2 — blocked

- Earlier findings: `[P1]` warm-white preview matte overwhelmed the dark canvas; `[P1]` the scaled viewport collapsed the contact sheet to three columns; `[P2]` toolbar safe-area alignment, title truncation, and the tall inspector drifted from the source; `[P2]` photo cells used tap gestures instead of semantic buttons.
- Fixes: restored a dark preview canvas; calibrated the application to the source aspect; preserved four columns at the scaled width; aligned the toolbar under the hidden title bar; compacted inspector rhythm; moved the histogram to an optional toolbar state; converted photo cells to Buttons.
- Post-fix evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/reference-vs-implementation.png` and `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/focused-inspector-comparison.png`.

### Pass 3 — passed

- Full-view and focused comparisons found no remaining actionable P0/P1/P2 issues.
- Primary interactions tested: select frame 002; run one-click conversion; observe `已去色罩` and `色罩已中和`; reset and observe `原始负片`; reselect frame 001; preserve sprocket state.
- Core diagnostics tested real NEF decode, conversion, sprocket preservation, histogram generation, supported extensions, and model persistence.

### Pass 4 — v0.2.0 regression passed

- Added multi-selection and batch controls without changing the four-region composition or hiding persistent controls.
- Full-view and focused evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/reference-vs-implementation-v0.2.0.png` and `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/focused-inspector-comparison-v0.2.0.png`.
- Multi-selection evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.2.0-multiselect.png` shows four consistently selected contact-sheet and filmstrip cells, `已选择 4 张`, `处理所选`, and `导出 4 张` states.
- Real UI flow verified: Shift-select frames 002–005; batch-convert four NEFs; verify uncorrected count 35 → 31 and completion message; batch-reset and verify 31 → 35; batch-convert frames 002–003; export two full-resolution JPEG files (4,134,572 and 3,104,929 bytes); batch-reset and restore frame 001.
- No new actionable P0/P1/P2 visual or interaction findings.

### Pass 5 — v0.3.0 library and preview regression passed

- Added real global library sections, roll management, offline-source recovery and soft trash without changing the scheme-2 four-region composition.
- Added original comparison, fit/zoom/pan, rotate and horizontal flip with persistent, non-destructive state.
- The first v0.3 layout pass exposed `[P2]` trailing inspector clipping at the target window width. Root cause was the preview toolbar's native intrinsic width; the final responsive toolbar switches to compact zoom controls while the inspector keeps all geometry controls.
- The next comparison exposed `[P2]` a three-column contact sheet after width redistribution. The final adaptive grid preserves four columns at the target viewport with smaller minimum cells.
- Final full-view evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/reference-vs-implementation-v0.3.0.png`.
- State evidence: original comparison, 90° rotation and trash/restore screenshots listed above. The personal library JSON hash remained `a0dfa342f79ccc1d56d7571651a6f10cf534feb5967509e6d22b02d450b87c0d` before and after UI regression.
- No remaining actionable P0/P1/P2 visual or interaction findings.

### Pass 6 — v0.4.0 automatic frame analysis passed

- Replaced fixed sprocket/aperture ratios with an automatic long-edge detector and persisted Dmin/Dmax, channel gamma, film-base color, sample counts and confidence.
- First implementation detected the bright outer carrier line at the right as the aperture edge, producing a visibly washed-out positive. This was a `[P1]` image-quality regression and was rejected against the published v0.3 binary.
- The final detector stops at the 35mm image-side boundary and samples inside it. On the real NEF it reports `77.2% × 75.8%`, `95%` confidence and about 1,000 valid film-base samples; tonal endpoints are back within the v0.3 baseline.
- The dashed boundary guide was exercised in landscape and after a 90° rotation. It follows non-destructive orientation state and never enters the rendered/exported image.
- Reanalysis changed the persisted analysis timestamp and reproduced the same boundary. UI QA ran against a temporary library path; the personal library hash remained `a0dfa342f79ccc1d56d7571651a6f10cf534feb5967509e6d22b02d450b87c0d`.
- Final same-state evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/v0.3-vs-v0.4-analysis.png`; boundary evidence: `/Users/jiguang/Documents/ChatGPT/胶卷 APP/qa/implementation-v0.4.0-boundary.png`.
- No remaining actionable P0/P1/P2 visual or interaction findings.

### Pass 7 — v0.9.0 development presets passed

- Added a compact native preset section between conversion and frame analysis without changing the scheme-2 four-region composition. It uses the existing Liquid Glass hierarchy, SF Symbols and semantic native controls.
- The inspector identifies the active built-in or custom look, groups menus by ownership, exposes save/import/export/delete actions, and shows a text + icon badge for multi-selection instead of relying on color alone.
- Real UI automation applied “高对比街拍” to all 36 linked NEFs, then verified a 1/35 split of per-frame rotation state remained intact while applying a different look to one frame.
- A custom preset was saved with orientation stripped, restored after process restart, exported as a portable document, re-imported with built-in-name collision avoidance, and deleted without changing already-applied photo settings.
- QA used isolated `/tmp` library and preset paths. The pre-QA personal-library baseline was `ffa4ca9c2cbd72324af8359192770fe02152034d493ab13f23ed5c1677612fae` and remained unchanged throughout this pass.
- The `ui-ux-pro-max` checklist informed the final native controls, clear disabled/destructive states, SF Symbol consistency, textual batch status and 4/8pt spacing rhythm. Its optional search script was absent from the installed skill package, so the fully read rule set was applied directly.
- No new actionable P0/P1/P2 visual, interaction or accessibility findings remain.

### Pass 8 — v0.12.0 color lab passed

- Added a compact film-stock recommendation section plus a progressively disclosed color-lab section while preserving the scheme-2 four-region layout and native Liquid Glass hierarchy.
- Three labeled wheels expose shadows, midtones and highlights directly. The selected wheel is identified by both blue stroke and text; segmented range selection, hue/amount sliders and accessibility adjustable actions provide non-gesture alternatives.
- Dragging the midtone wheel changed the isolated asset from `28° / 30` to `180° / 100`, immediately updated the central NEF preview and persisted the exact values to the isolated library.
- Restart QA restored the three-way state and active `JNL 暖调测试` LUT. Applying the Kodak Gold 200 recommendation then restored its exposure/white-balance/grading values while retaining the LUT UUID.
- Real NEF pixel diagnostics confirmed both GPU three-way grading and Core Image Cube LUT alter the subject aperture while sampled sprocket-border pixels remain unchanged; LUT-enabled full-resolution JPEG export also passed.
- QA used isolated library, preset, template and color-look paths. The personal-library SHA-256 remained `ffa4ca9c2cbd72324af8359192770fe02152034d493ab13f23ed5c1677612fae`.
- The `ui-ux-pro-max` checklist drove labeled native controls, single primary recommendation action, SF Symbols, destructive LUT confirmation, 4/8pt rhythm and keyboard/slider alternatives. Its optional search script remained an invalid placeholder, so the complete rule set was applied directly.
- No new actionable P0/P1/P2 visual, interaction or accessibility findings remain.

### Pass 9 — v0.13.0 export workflow passed

- Replaced direct single/batch save panels with one native Liquid Glass settings sheet. Format, bit depth, output color space, JPEG quality, suffix, destination and task count are visible before the single primary “加入导出队列” action.
- Added a toolbar queue affordance with a numeric badge plus a dedicated queue sheet. Waiting, running, completed, failed, cancelled and cancellation-requested states use SF Symbols and text as well as color.
- A real 6048 × 4032 NEF exported to isolated storage and appeared as completed with a reveal action. The persisted job survived a process restart with its immutable recipe and snapshot.
- Simulating an interrupted running job caused automatic recovery and a second successful export. The existing destination was preserved and the recovered job moved to a `-2.jpg` path.
- Core Image file diagnostics confirmed full-resolution JPEG output and true 16-bit Display P3 TIFF output; the personal-library SHA-256 remained `ffa4ca9c2cbd72324af8359192770fe02152034d493ab13f23ed5c1677612fae`.
- The `ui-ux-pro-max` checklist drove the single-primary-action sheets, status visibility, labeled controls, SF Symbol consistency, destructive cancellation styling and non-color-only feedback.
- No new actionable P0/P1/P2 visual, interaction or accessibility findings remain.

### Pass 10 — v0.14.0 local correction workspace passed

- Added one compact local-correction section inside the existing scheme-2 inspector. Native glass buttons expose neutral-region sampling and radial masks; completed samples use icon, text and numeric gains rather than color alone.
- Real 6048×4032 NEF QA persisted a point-sampled white balance and multiple radial masks. Center/radius dragging and precise exposure, contrast, saturation, temperature, tint and feather sliders update the same non-destructive source-space model.
- Rotation, horizontal flip, source crop and sprocket-preservation coordinate paths were exercised through shared golden tests. Presets and virtual frames do not leak per-frame point or mask coordinates.
- Automatic skin protection is described in-product as local pixel-color analysis, not face recognition. It protects chroma effects while preserving local exposure/contrast and extended linear color values.
- A system memory warning during the initial stress pass was treated as a release blocker. The final build disables cross-frame CI intermediate caching, cancels stale RAW work and bounds true 240-pixel thumbnails to 96 entries.
- On an isolated 36-frame NEF library, rapid switching peaked near 813 MB and continuous mask dragging near 798 MB; settled footprint returned to roughly 110–127 MB. No empty/old thumbnail, stale WB or preview-generation race remained.
- The personal library SHA-256 remained `ffa4ca9c2cbd72324af8359192770fe02152034d493ab13f23ed5c1677612fae` throughout QA.
- No new actionable P0/P1/P2 visual, interaction, accessibility or memory findings remain.

### Pass 11 — v0.15.0 density-development release gate passed

- Added an explicit `JNL 密度` / `0.14 兼容` method selector and a compact Dmin/Dmax calibration card inside the existing inspector hierarchy. Sampling instructions, source markers, roll synchronization, clear/cancel actions and automatic-fallback state use text and symbols rather than color alone.
- Density analysis consumes Float32 linear RGBA and preserves signals below 8-bit precision. Golden tests cover exact base/dense anchors, geometric midpoint, exponential-paper endpoints, row-order equivalence, invalid-density fallback and legacy JSON behavior.
- The real public Ektar fixture exercises 16-bit decode, the infrared fourth channel, Float32 density statistics and opaque output. The CC0 ColorChecker scene provides deterministic synthetic-negative truth; neither fixture is copied into Git or tied to the user's former private library.
- CPU/GPU density parity is checked on generated pixels. A separate final-composite diagnostic verifies that exposure/white-balance changes affect the aperture while the retained sprocket corner remains unchanged.
- The density calibration model keeps measured RGB references when synchronizing a fixed-exposure roll, but removes source-only coordinates from presets and virtual frames. Documents created before 0.15 resolve to the legacy method to preserve their existing appearance.
- The current release gate is 60 shared tests on macOS and 63 expected in the Windows workflow (60 shared plus 3 WIC tests). Windows shares the CPU model and persistence contract, but its Win32 preview does not yet expose the complete two-anchor calibration UI.
- No real camera-RAW integration result is claimed for v0.15.0.

## Follow-up Polish

- `[P3]` Replace the compatibility Core Image kernel-language implementation with a precompiled Metal CI kernel after the full Xcode toolchain is installed; current macOS 27 runtime behavior is correct, but the compatibility initializer emits a deprecation warning.
- `[P3]` Add automatic frame-aperture detection for scan rigs whose film placement differs from the current 35mm camera-scan geometry.

## Implementation Checklist

- [x] Match source viewport, theme, and selected state.
- [x] Verify full-view composition at equal normalized dimensions.
- [x] Verify inspector typography, sliders, colors, and sprocket controls in a focused comparison.
- [x] Exercise selection, multi-selection, conversion, reset, batch export, status, RAW decode, and histogram paths.
- [x] Exercise original comparison, zoom/fit, rotation, soft trash/restore, offline-record preservation and relink-safe persistence.
- [x] Exercise automatic aperture detection, Dmin/Dmax persistence, low-confidence fallback, dynamic no-sprocket crop, reanalysis and orientation-aware boundary overlay.
- [x] Exercise built-in/custom presets, 36-frame batch application, per-frame orientation preservation, restart persistence and JSON import/export/delete.
- [x] Exercise film-stock recommendations, three-way wheel/slider input, Cube LUT persistence, masked GPU preview and LUT-enabled full-resolution export.
- [x] Exercise color-managed JPEG/16-bit TIFF export, persistent background queue, filename collision safety and interrupted-task recovery.
- [x] Exercise regional WB latest-wins, mask dragging/precision controls, skin protection, restart persistence, coordinate isolation and RAW memory stress.
- [x] Exercise density anchors, Float32 precision, CPU/GPU parity, legacy-library compatibility, public-fixture integrity and final sprocket compositing.
- [x] Resolve all P0/P1/P2 findings.

final result: passed
