# Frame, straighten and crop
The order matters: straighten first, then set the frame, then crop. JNL calculates in the same order.

<!-- topic: frame -->
## The frame
The frame is the part of the film that holds the picture. The film edge and the light around it do not count for exposure and colour.

- [Fit to film frame](app:command/fitFrame) straightens along the frame edges and fits the frame. This is usually enough.
- If it is not right, choose [Adjust aperture manually](app:command/editAperture) and drag the four edges on the photo.
- [Restore automatic aperture](app:command/automaticAperture) goes back to the detected frame.
- [Show aperture boundary](app:command/overlay) shows the edges JNL has found.

<!-- topic: straighten -->
## Straighten
- [Auto-straighten](app:command/autoLevel) looks for a horizon or a wall first, and uses the frame edge if there is none.
- [Straighten with a line](app:command/level): drag along something that should be level or upright.
- [Auto-straighten roll](app:command/levelRoll) shows the result for each photo before you decide.
- If the camera was not parallel to the film, use the two keystone sliders in [Geometry](app:panel/geometry).

<!-- topic: crop -->
## Crop
After developing, press `R` or choose [Crop](app:command/crop).

- `X` switches the orientation, `O` changes the guide, the arrow keys nudge the crop, and Shift makes larger steps.
- Return finishes. Esc discards this crop.
- The ratios include film formats such as 6×4.5, 6×7 and XPan, and common paper sizes.
- Nothing is lost. [Clear crop](app:command/resetCrop) brings the whole frame back.

<!-- topic: sprockets -->
## Keep the sprocket holes
Turn on “Keep sprockets” on the [Frame page](app:panel/sprockets) to export the film edge and the holes as well.

On the Frame page, choose “None”, “Own” or “Roll” under “Film edge”. For example, if a close crop has no holes, choose “Roll” and pick another full-frame 35 mm negative from the same roll with “Use a frame with sprocket holes…”. After measuring, frames without an edge use that saved edge too.
