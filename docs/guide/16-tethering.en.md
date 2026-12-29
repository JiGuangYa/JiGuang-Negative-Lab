# Tethered capture
<!-- topic: tether -->
## See each frame as you copy it
JNL does not control the camera. It watches a folder, and takes in every photo the camera software saves there.

1. In the software of your camera maker, choose a folder for new photos.
2. Choose [Tethered capture](app:command/tether) and the same folder.
3. Choose a new roll or an existing one.
4. Click “Start” and press the shutter.

- “Convert negatives” shows you the positive right away.
- “Develop like the previous photo” keeps the roll even.
- If you shoot RAW and JPEG together, JNL takes only the RAW file.
- JNL warns you if the newest copy is overexposed, underexposed or perhaps out of focus, while the film is still in the holder.

In the capture bar, open **Tethered capture options → Corner focus and lighting** to check the latest file, even if you are viewing an earlier one. The filename stays fixed while the panel is open. Reopen it after the next capture. [Compare several detailed frames or measure an empty gate](02-scanner.en.md). Cancel at any time. Capture and export continue.

Choose the same command again to stop. The photos stay in the library.

<!-- topic: tether-export -->
## Export as you shoot
Turn on “Convert negatives”, choose a writable export folder and select the current recipe or one saved export plan. Keep the watched folder and the export folder separate, with neither inside the other. Check what to do if a file exists, then turn on “Auto export”.

Each new photo joins the export queue once its first analysis finishes. The bar counts exports and failures. If the roll’s film base, white point or shared range changes a picture, the bar counts it as out of date. Choose “Export again” to update just those photos using the same file conflict rule.

A full disk or a missing folder stops auto export. Photos keep coming in. Check the queue, then turn auto export back on in the capture options. Ending capture lets queued files finish.

<!-- topic: three-light -->
## One negative under three lights
Keep the film flat and the camera fixed. Lock focus, aperture and white balance. Photograph each frame three times under separate red, green and blue lights. Use consistent exposure settings for each light. Save whole originals with increasing file numbers. For tethering, wait for the files to finish arriving. Capture settings stay as chosen. Turn off auto export yourself if you do not want separate exports of the exposures.

1. Calibrate with a uniform neutral target or a clear light path without film. Use the same camera, lights, settings, decoder and flat field as the scans. Measure the matching linear channel for each light, using the median of a clean, unclipped area. Divide one target level by each reading. For readings 0.25, 0.50 and 0.40 and a target of 0.50, enter 2, 1 and 1.25 in R, G, B order. Never balance the average colour of the scene or the orange mask.
2. Select 3 to 36 whole originals in one folder and roll. Choose [Combine RGB exposures](app:command/threeLight). The groups follow filename order, even when transfers finish out of order. Check every name and choose each group’s actual light order. Cancel and reselect if a shot is missing, repeated or unrelated. Later arrivals stay outside this review.
3. Enter your three calibrated gains and confirm. JNL reads the matching component of each full-resolution linear sRGB scan before development. On a monochrome camera the components are equal. It aligns small shifts and turns against red, trims the uncovered edges and reduces all channels by the same factor if highlights exceed white. Only confirm if you know the order and calibration. Monochrome files alone cannot identify the light.
4. Each group adds one undeveloped 16-bit linear sRGB TIFF in a new RGB folder beside the originals. Convert it like a colour negative to print or export. Undo removes the batch from the library and keeps its files for Redo.

JNL refuses incomplete, duplicate, clipped or mismatched shots, weak detail and excessive movement. Check the group, exposure and alignment. Reshoot with visible detail across the frame if needed. A cancelled or failed batch adds no photos. Keep space available for temporary files and all TIFFs. After an interruption, look for a complete RGB folder before trying again.
