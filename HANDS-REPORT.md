# HANDS round 6 report

## Postponed

- Finished: no user-facing item is finished. The worktree contains an untested WIP for speed edit only. No build, test, parity check, screenshot, or e2e run was performed after the edits. `git diff --check` passed.
- WIP commit: `wip: speed edit` will add the shared `SpeedEditControl`, selection-aware offset/reset logic, saturation control, bridge command DTO, shortcut bindings, and partial macOS/Windows gesture wiring.
- Broken or incomplete: generated bridge files were not regenerated, so Swift/TypeScript contract output is stale. The UI key/pointer path is incomplete, localization and parity entries are missing, no tests were added, and the code may have compile errors. MIDI, pen pressure/touch, and slider-feel work were not started.
- Design decided: modified chords default to Option/Alt plus E/C/T/N/B/W/S. A hold creates a baseline snapshot, drag/wheel applies an offset to every editable selected photo, arrow keys apply fixed steps, double tap resets to each photo’s starting value, and the hold coalesces into one undo step while locked photos are filtered through `changeable`.
- Next steps: (1) compile and fix the Swift shared/bridge code, then run `node scripts/generate-bridge.mjs`; (2) finish Windows key, wheel, drag, readout, shortcut settings, localization, parity markers and tests; (3) finish macOS readout and event behavior, run focused Swift/UI/parity checks, screenshot the mock, then commit a non-WIP release.
- Findings: the existing bridge `adjust` command only targets the selected photo, so speed edit needs its own shared command to preserve per-photo offsets across multi-selection. `AdjustmentControlSpec` had no global saturation control even though `FilmAdjustments` stores saturation.
