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
- Press Tab to reach an edge or corner, then use the arrows to resize the crop. Shift+Tab goes back. In “Perspective crop” the arrows move just the selected corner.
- Return finishes. Esc discards this crop.
- The ratios include film formats such as 6×4.5, 6×7 and XPan, and common paper sizes.
- Nothing is lost. [Clear crop](app:command/resetCrop) brings the whole frame back.

<!-- topic: sprockets -->
## Film edge and sprocket holes
“Film edge” on the [Frame page](app:panel/sprockets) has three choices:

- **None**: only the picture, exported as cropped.
- **Own**: keeps this frame’s own film edge and sprocket holes. The border color covers what is cropped away.
- **Roll**: puts the film edge and sprocket holes of another frame of this roll around the picture. The picture stays the same. Use it for photos scanned without their holes.

With “Roll”, first choose a frame that shows both rows of sprocket holes in full. The whole roll shares its edge. The preview, thumbnails, exports and prints show it; comparisons show only the picture. A long edge set for the export includes the film edge.
