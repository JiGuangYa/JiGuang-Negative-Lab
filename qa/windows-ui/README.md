# Windows workspace visual review

These headless Chromium captures use the mock library, Simplified Chinese and the browser Mica approximation. The procedural scans show layout, glass contrast and editing feedback. They are unsuitable for color comparisons. Native caption buttons, actual Mica and Windows font rasterization need a host capture.

| Viewport and theme | Selected views |
| --- | --- |
| 1440 × 900 dark | [Develop](1440-dark-develop.webp) · [Color](1440-dark-color.webp) · [Crop](1440-dark-crop.webp) · [Queue](1440-dark-queue.webp) · [Update](1440-dark-update.webp) |
| 1440 × 900 light | [Expanded contact sheet](1440-light-contact.webp) · [Heal](1440-light-heal.webp) · [Mask](1440-light-mask.webp) · [Export](1440-light-export.webp) · [Settings](1440-light-settings.webp) |
| 1920 × 1080 dark | [Filmstrip](1920-dark-filmstrip.webp) · [Split](1920-dark-split.webp) |
| 1920 × 1080 light | [Zoomed HUD](1920-light-hud.webp) |

Run `cd ui && pnpm screenshots` after [setup](../../docs/windows-ui.md). The suite writes 72 PNGs under `ui/output/screenshots/` with names like `1440-light-contact.png`. Each size and theme covers empty, develop, filmstrip, contact, hud, color, local, frame, info, crop, heal, mask, export, queue, split, settings, shortcuts and update. The curated copies retain screen dimensions and use `cwebp -q 86 -m 5`. Mock export progress and import times vary with capture timing.

Review against the Mac glass, crop, wheel and strip references in the parent directory led to a second HUD row in narrow previews, shorter zoom tracks, independent color-wheel surfaces, clearer crop dimensions and stable popup positioning. The grid capture verifies the widened contact sheet and loaded thumbnails. The four-job queue illustrates completed, running and waiting states together.
