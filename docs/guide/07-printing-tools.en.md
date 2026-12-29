# Darkroom tools
<!-- topic: printer -->
## Lab printer keys
Press `K` for [Lab printer keys](app:command/printerKeys). One hand corrects the photo, the other goes to the next one.

<!-- table: printer-keys -->
| Action | macOS | Windows |
| --- | --- | --- |
| Lighter | `Q` | `Q` |
| Darker | `A` | `A` |
| More contrast | `W` | `W` |
| Less contrast | `S` | `S` |
| More magenta | `E` | `E` |
| More green | `D` | `D` |
| Warmer | `R` | `R` |
| Cooler | `F` | `F` |
<!-- end -->

Hold Shift for a third of a step. Press `K` again to put the keys away.

<!-- topic: burning -->
## Burning and dodging
In the darkroom, more light makes a part of the print darker, and holding light back makes it lighter. JNL does this with [local masks](app:panel/local).

- [Add radial mask](app:command/addMask): an ellipse, for a face or a window.
- A linear gradient darkens a sky. The luminance and colour ranges select only certain tones or colours.
- Tab to a handle and use the arrows to adjust it. Move a gradient by its midpoint, or adjust its start and end separately. Hold Shift for larger steps.
- Areas can be added to a mask or taken away from it.
- [Burn the edges](app:command/burnEdges) darkens the border of the cropped picture and keeps the eye inside.
- “Show mask” shows what a mask covers.

<!-- topic: print-map -->
## For a print in the darkroom
[Dodge and burn map](app:command/printMap) draws your masks on one page, with the stops for each. Enter a base exposure and it also gives the seconds. Save it as PNG or PDF and take it with you.
