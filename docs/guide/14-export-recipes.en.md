# Export
<!-- topic: export -->
## Export photos
Select photos and choose [Export current photo](app:command/exportSelection).

<!-- table: export -->
| Option | Choices |
| --- | --- |
| Format | JPEG, TIFF, AVIF |
| Bit depth | 8, 16 |
| Colour space | sRGB, Display P3, Adobe RGB (1998) |
| Print resolution (dpi) | 200, 240, 300, 360, 600 |
<!-- end -->

- For the web: JPEG and sRGB.
- For an archive or more editing: 16-bit TIFF and Adobe RGB.
- JNL never enlarges a photo. If the original is smaller, its own size is used.
- JPEG always has 8 bits.
- AVIF has its own quality slider and supports 8-bit or 10-bit output. It keeps the ICC profile and baked orientation, and omits XMP when catalogue metadata is off.
- Photos that are not developed or are offline are skipped and listed.

Choose **Preview JPEG at 100%** to inspect the first ready photo with the main JPEG recipe. JNL encodes one temporary file with the actual export settings and reopens it. Each output pixel occupies one display pixel. Use the horizontal and vertical sliders or focus them with Tab and press the arrow keys. Coordinates start at the top left. Adjust quality, size or sharpening to compare the same part of the picture. Close the preview to cancel. Nothing enters the queue or the export folder.

The sample’s byte count covers the complete JPEG. JNL estimates the other files by output dimensions, with rough figures for extra plans and different colour modes. Grain and detail can change the result. Totals round up to whole kB (1,000 bytes), exclude same-name skips and flag missing sizes. The separate disk-space check accounts for replaced files. Preview is unavailable above 100 million source or output pixels, above 128 MiB per JPEG or when memory is tight. The platform’s scan limit also applies.

For grading in another app, choose **Picture → Flat master**. JNL writes a 16-bit TIFF ending in `-flat.tif` for each developed negative. It keeps framing, crop, straightening, rotation and dust repairs. It skips white balance, tone, curves, the mixer, grading, LUTs, masks, black-and-white toning, sharpening and margins. Keep the embedded density profile when opening it. To get both files, save the master as a plan, switch back to **Finished**, choose JPEG and tick the master plan.

To invert a scan in another RAW developer, choose **Picture → Linear negative DNG**. JNL uses the framing of each developed negative and saves a new `-negative.dng`. The file still looks negative. It keeps flat-field correction, dust repairs, crop, straightening, orientation and the selected size. It omits inversion, colour edits, film edges, margins and sharpening. Slides, retouched copies and undeveloped frames are skipped.

The 16-bit RGB samples store linear scan light in sRGB primaries (D65). The scanner or camera decoder has already interpreted the input. The original sensor mosaic and the scene in front of the film cannot be recovered. Unlike the flat TIFF, this file contains no optical density transform. JNL reserves one stop above white. Values outside 0–2 are clipped. If your developer ignores the +1 EV baseline, raise exposure one stop. Disable automatic tone adjustments before comparing applications. Each side must be 22–64,000 pixels and the file must fit below 4 GiB.

**This product includes DNG technology under license by Adobe.**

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

If a different folder appears at the selected path, JNL keeps the export settings open. Reconnect the original drive and try again, or select the new folder explicitly. Check the same-name setting before confirming a replacement.

If one original goes offline, the other photos continue. [Find the original](topic:relink), then retry the failed photo. If the destination disappears, reconnect it or choose another folder for the waiting files. If only the final queue save failed, check free space and write permissions, then choose “Retry save”. Completed files stay in place.

<!-- topic: editor -->
## Other editing software
[Edit in Another App](app:command/externalEdit) opens the photo as a 16-bit TIFF in the software of your choice. When you save there, JNL updates its copy, which stands beside the original photo.

<!-- topic: share -->
## Share quickly
[Copy photo](app:command/copyPhotos), then paste it into a chat or a mail. You can also drag a thumbnail to another program. These pictures contain no place, notes or camera data.

<!-- topic: notify -->
## Tell me when it is done
If exporting, developing or printing takes more than 20 seconds while you use another program, the system notifies you. Turn off “Notify when done in the background” in [Settings](app:settings) if you do not want this.

<!-- topic: command-line -->
## Develop from the command line
Run `'/Applications/JiGuang Negative Lab.app/Contents/MacOS/jnl' --help` on macOS. In Windows PowerShell use `& (Join-Path $env:LOCALAPPDATA 'Programs\JiGuang Negative Lab\jnl.exe') --help`. The installer leaves PATH unchanged.

Use the same path in place of `jnl` in `jnl develop scans --out prints --roll`. This develops all scans as one roll, shares the film base and white point where possible, and writes JPEGs to prints without opening the library. Use `jnl presets` for preset names. Existing files are kept unless you pass `--overwrite`. Originals are always protected.

Press Ctrl-C to stop. Finished exports stay in place. For scripts, add `--json` and read standard output to the end for the summary. Diagnostics go to standard error. If the reader closes early, the next write stops the batch.

<!-- topic: shortcuts-export -->
## Develop and export with Shortcuts
On Mac, add “Develop and Export” in Shortcuts. Pass in photos, choose an export folder and optionally a development preset. The action returns the finished JPEGs to the next action. A file with the same name stops that photo from exporting. If any photo fails, the action reports an error and keeps the successful exports.

On Windows, run the [command line](topic:command-line) in PowerShell with `--json`. Pass each successful record’s `output` path to the next command.

## Printer and paper soft proof

Open Settings and choose a printer or paper ICC profile under **Printer and paper soft proof**. The preview uses the selected rendering intent and can mark colours outside the profile in red. This is a view-only transform. Exports, thumbnails, print payloads and the original scan remain unchanged.

If the profile is moved or damaged, JNL leaves the normal preview visible and explains the problem in Settings. Choose the profile again after moving it. Perceptual, relative colorimetric, saturation and absolute colorimetric intents are available.
