# Export
<!-- topic: export -->
## Export photos
Select photos and choose [Export current photo](app:command/exportSelection).

<!-- table: export -->
| Option | Choices |
| --- | --- |
| Format | JPEG, TIFF |
| Bit depth | 8, 16 |
| Colour space | sRGB, Display P3, Adobe RGB (1998) |
| Print resolution (dpi) | 200, 240, 300, 360, 600 |
<!-- end -->

- For the web: JPEG and sRGB.
- For an archive or more editing: 16-bit TIFF and Adobe RGB.
- JNL never enlarges a photo. If the original is smaller, its own size is used.
- JPEG always has 8 bits.
- Photos that are not developed or are offline are skipped and listed.

For grading in another app, choose **Picture → Flat master**. JNL writes a 16-bit TIFF ending in `-flat.tif` for each developed negative. It keeps framing, crop, straightening, rotation and dust repairs. It skips white balance, tone, curves, the mixer, grading, LUTs, masks, black-and-white toning, sharpening and margins. Keep the embedded density profile when opening it. To get both files, save the master as a plan, switch back to **Finished**, choose JPEG and tick the master plan.

Next time, [Export with Previous Settings](app:command/exportPrevious) does the same again.

<!-- topic: print-size -->
## For a print shop
Turn on “Print size” in the export settings and choose paper and dpi, or enter your own sides. The whole photo fits on the paper without cropping. If there are too few pixels, JNL tells you the real dpi.

<!-- topic: plans -->
## Export plans
Save settings you use often as plans, and tick several to export them all at once. File names can be built from fields such as roll name and frame number.

<!-- topic: queue -->
## The export queue
[Show export queue](app:command/exportQueue) shows progress and the reason for a failure. If the disk is full or disconnected, the queue pauses and can go on later. For photos you changed after exporting, choose [Export changed photos again](app:command/reexportChanged).

<!-- topic: editor -->
## Other editing software
[Edit in Another App](app:command/externalEdit) opens the photo as a 16-bit TIFF in the software of your choice. When you save there, JNL updates its copy, which stands beside the original photo.

<!-- topic: share -->
## Share quickly
[Copy photo](app:command/copyPhotos), then paste it into a chat or a mail. You can also drag a thumbnail to another program. These pictures contain no place, notes or camera data.

<!-- topic: notify -->
## Tell me when it is done
If exporting, developing or printing takes more than 20 seconds while you use another program, the system notifies you. Turn off “Notify when done in the background” in [Settings](app:settings) if you do not want this.
