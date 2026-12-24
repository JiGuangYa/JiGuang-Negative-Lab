# Learning from ArtCraft

The [ArtCraft projects](https://github.com/storytold) rebuild the well-known
photo, video and document editors in Rust. In December 2026 JNL read
LightCraft (`4621ebe`), PhotoCraft (`f1707fe`), FilmCraft (`5a1dcee`),
PdfCraft (`4bf76a9`) and craft-libs (`6a308f6`) and noted what a film
photographer would miss in JNL. This page keeps the list and its state.

Rules for the work:

- The projects are published under MIT OR Apache-2.0. Ideas are used freely.
  Code or a rule that is taken over is named where it stands in JNL and in
  `Support/ThirdPartyNotices.md`, with its file and revision.
- The name ArtCraft, its logos and icons are trademarks and stay out.
- The look stays native: Liquid Glass on macOS, Fluent on Windows. Order and
  grouping of the tools may follow where they are the more sensible ones.
- Every point ships on both platforms or on neither.

| # | Point | Seen in | JNL |
|---|---|---|---|
| 1 | Set the scan upright first; frame, crop and every tool then work on the upright picture | LightCraft, `geom` | 0.29.0 |
| 2 | Geometry acts on the whole scan, so a frame can reach every real pixel | LightCraft, `geom` | 0.29.0 |
| 3 | One command finds the frame on the film, sets it upright and cuts along it | LightCraft, `film`, “Crop to Frame” | 0.29.0 |
| 4 | Turning shrinks the crop only as far as needed, and it grows back | LightCraft, `geom/crop_drag` | 0.29.0 |
| 5 | Film base and density are measured inside the upright frame | LightCraft, `film/frame` | 0.29.0 |
| 6 | Composition guides to choose from, angle and pixels beside the pointer | LightCraft, crop overlay | 0.29.0 |
| 7 | Perspective crop by four corners | PhotoCraft | planned |
| 8 | Linear, luminance and colour masks that add and subtract | LightCraft, masks | planned |
| 9 | Mask overlay and one amount for the whole mask | LightCraft, masks | planned |
| 10 | Eight-colour mixer | LightCraft, colour mixer | planned |
| 11 | A view that makes dust stand out | LightCraft, visualize spots | planned |
| 12 | Hairs and scratches found without an infrared channel | LightCraft, `film-defects.md` | planned |
| 13 | Drag on the photo to bend the curve | LightCraft, targeted adjustment | planned |
| 14 | Switch a group of adjustments off and on | LightCraft, panels | planned |
| 15 | Preset amount from 0 to 200 % | LightCraft, presets | planned |
| 16 | Roll-off for highlights and shadows | LightCraft, `film` | planned |
| 17 | Waveform and vectorscope | FilmCraft, scopes | planned |
| 18 | A list of the edits made, to go back to any of them | PhotoCraft, history | planned |
| 19 | Search by value: `rating:>3 iso:>400` | LightCraft, library | planned |
| 20 | Adjust all selected photos together | LightCraft, auto sync | planned |
| 21 | Keep the computer awake during long jobs | LightCraft, `background-tasks.md` | planned |
| 22 | Navigator while zoomed in | LightCraft, navigator | planned |
| 23 | Compare more than two photos | LightCraft, survey | planned |
| 24 | Rename many files by a template | LightCraft, library | planned |
| 25 | Notice duplicates on import | LightCraft, import | planned |
| 26 | Search for a command on macOS too | PhotoCraft, command search | planned |
| 27 | Shortcuts of one's own | PhotoCraft, key map | planned |
| 28 | What is new after an update, and a log for reports | LightCraft, shell | planned |
| 29 | Library written as a log with snapshots | LightCraft, `catalog-persistence.md` | planned |
| 30 | Every action is a command that a script can call | all, `control-protocol.md` | begun |

Three things about the layout:

| | Point | JNL |
|---|---|---|
| A | A rail of tools decides what the panel beside it shows | planned |
| B | Panel sections fold, with the histogram fixed above them; each has a switch and a reset | planned |
| C | Masks in a list, with add and subtract side by side | planned |
