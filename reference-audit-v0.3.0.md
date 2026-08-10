# JNL v0.3.0 — NextFrame reference audit

## Audit scope

- Local product: NextFrame 2.27.0 (`/Applications/NEX.app`).
- Demonstration: `NextFrame怎么用？10分钟带你了解所有功能_哔哩哔哩_bilibili.mp4` (587 seconds).
- User goal: identify the reference workflows worth carrying into JNL while keeping JNL's scheme-2 multi-roll library and native macOS 27 visual system.
- Mode: combined UX and screenshot-level accessibility audit. This does not claim full accessibility compliance because the video does not expose keyboard focus, VoiceOver or error-recovery behavior.

## Captured flow

1. **Negative workspace — healthy.** A thumbnail rail, large film preview and deep inspector make the selected frame and next action clear. The current folder is the only visible organizing unit, so it does not replace a durable multi-roll library. Evidence: `qa/audit-v0.3.0/01-nex-launch.png`.
2. **Strip import and frame extraction — powerful, specialist-heavy.** The demonstration covers long scan strips, automatic/manual frame cutting, rotation and Dmin/Dmax sampling. These are valuable common-scenario tools, but the dense controls assume existing film-scanning knowledge. Evidence: `qa/audit-v0.3.0/03-import-and-source.png` and `04-contact-sheet-and-edit.png`.
3. **Tone and histogram — healthy.** Conversion, per-channel density limits, histogram feedback and clipping cues are close to the core photographic task. JNL should keep the one-click default while progressively exposing deeper controls. Evidence: `qa/audit-v0.3.0/05-tone-and-histogram.png`.
4. **Color grading — capable but dense.** Regional white balance and three-way wheels support difficult negatives. The inspector becomes long and visually uniform, which increases search cost and raises contrast/target-size risks that screenshots alone cannot fully verify. Evidence: `qa/audit-v0.3.0/06-color-grading.png`.
5. **Export — healthy with room for clearer presets.** JPEG, HEIC, TIFF and HDR choices, size limits and automatic folders cover several delivery scenarios. The modal is understandable, although HDR terminology needs contextual help for non-expert users. Evidence: `qa/audit-v0.3.0/07-export-workflow.png`.

## v0.3.0 product decisions

- Preserve JNL's stronger contact-sheet, bottom-filmstrip and multi-roll information architecture.
- Implement missing high-frequency preview behavior now: fit/zoom/pan, before/after source comparison, rotate and flip.
- Implement real linked-library safety now: soft trash, restore, offline-source detection, relink by filename, roll rename and non-destructive removal.
- Replace decorative smart albums with live filters for unconverted and offline originals.
- Defer scan-strip cutting, Dmin/Dmax sampling, regional color grading, dust removal and HDR presets to later milestones instead of crowding the one-click personal workflow.

## Accessibility evidence and limits

- JNL controls added in this milestone have tooltips/accessibility labels, disabled states during incompatible work, and text status for comparison, rotation and missing originals.
- Screenshot evidence confirms visible state changes and disabled affordances, but keyboard focus order, VoiceOver announcements, contrast ratios and magnification gesture alternatives still need direct assistive-technology testing.
