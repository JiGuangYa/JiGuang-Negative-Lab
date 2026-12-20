# JNL on Windows 11

These are full-size Windows.Graphics.Capture images from the packaged x64 app on Windows 11 Pro build 26320 with WebView2 160.0.4443.27 and an RX 6750 XT. All windows used the isolated Simplified Chinese simulation. The pictures, paths, update and export jobs are fixtures. For the five rounds of critique and Microsoft and Mac comparison sources, see [the review notes](../../docs/windows-ui.md#real-windows-design-review).

[![JNL zoomed preview, 125% dark](zoom-125-dark.webp)](zoom-125-dark.webp)

## Scale and theme

| WebView2 scale | Captured pixels | Dark | Light |
| --- | --- | --- | --- |
| 100% | 1424 × 892 | [Develop](develop-100-dark.webp) | [Develop](develop-100-light.webp) |
| 125% | 1784 × 1117 | [Develop](develop-125-dark.webp) | [Develop](develop-125-light.webp) |
| 150% | 2144 × 1342 | [Develop](develop-150-dark.webp) | [Develop](develop-150-light.webp) |

Each test used a 1440 × 900 logical outer window scaled to the target. DWM omits the invisible resize border. The physical monitor remained at 125% throughout, so the system caption glyphs retain their native pixel dimensions. The script never changes the system scale or foreground window.

## Interaction states

| Area | Windows captures |
| --- | --- |
| First run and library | [Empty and TeachingTip](empty-100-dark.webp) · [Filmstrip](strip-150-dark.webp) · [Update notice](update-100-light.webp) |
| Glass and editing | [Dark zoom](zoom-125-dark.webp) · [Light zoom](zoom-150-light.webp) · [Color](color-100-dark.webp) · [Crop](crop-150-light.webp) · [Mask](mask-100-dark.webp) |
| Menus and dialogs | [Palette](palette-150-dark.webp) · [Settings](settings-125-light.webp) · [Split](split-125-dark.webp) · [Export](export-125-dark.webp) · [Queue](queue-125-light.webp) |

The [capture tool](../../scripts/windows/capture-window/README.md) binds to one verified JNL window. PNGs were compressed with Pillow 11.3.0 as WebP at quality 89, method 5, without cropping or resizing. The dark zoom capture shows spatially varying Mica in the title bar and sidebar. Most inactive frames show the solid material color. Mica For Everyone and Windhawk were installed. The Develop matrix and the last five dialog captures plus Crop and Mask use build `4fdb316`. The remaining six non-modal scenes use `c8b4b59`, before the change to the dialog Smoke boundary.

## Headless coverage

From `ui/`, run `pnpm screenshots` after [setup](../../docs/windows-ui.md#verification-and-feature-changes). The suite writes 72 PNGs to `ui/output/screenshots/` across 1440 × 900 and 1920 × 1080 in both themes. Each combination covers empty, develop, filmstrip, expanded contact sheet, zoomed HUD, color, local, frame, info, crop, heal, mask, export, queue, split, settings, shortcuts and update. These browser checks use a solid background. Review the native frame and material in the Windows captures above.
