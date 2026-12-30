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
- **Roll** adds the edge measured on one negative to the photos set to “Roll”. It keeps the cropped picture intact and uses your chosen border color.

Set “Read edge as” before choosing or changing the source. Use a developed, single-frame scan with at least 1024 pixels on the long side and 320 on the short side, in either orientation. The picture inside must be at least 256 pixels on its shorter side. Leave at least 8 pixels of clear film around each side.

- **35 mm** accepts full, half and panoramic frames. Include both rows of sprocket holes. Each row needs at least three complete holes in the scan. JNL traces the holes it sees.
- **120 film** is for a known unperforated negative in 6×4.5, 6×6, 6×7, 6×9, 6×12 or 6×17. Show clear film on all four sides. If the base is neutral, also include a strip of light beyond both film edges. JNL measures the margins and leaves out the holder. The result has no holes. A missing row on a 35 mm scan never switches the format to 120.

If the edge is too faint, covered by a holder or cut off, check the aperture first. Try a wider scan or another negative if needed. Cancelling or failing a measurement keeps the previous edge. A saved edge still works when its source is offline.

The preview, thumbnails, test strip, exports and prints show the edge. Comparisons show only the picture. Export size includes the edge. Jobs already in the queue keep the edge selected when they were added.
