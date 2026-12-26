# Something looks wrong
Find what you see and try the steps in order.

<!-- topic: cast -->
## The whole photo has a colour cast
1. Check the film base: click “Dmin base” in [Conversion](app:panel/conversion), then the film edge outside the frame.
2. Try [Auto white balance](app:command/autoBalance). It needs other photos of the roll.
3. Use [Sample neutral white balance](app:command/neutralBalance) on something grey.
4. If you are not sure which cast it is, use [Magnify color cast](app:command/castView).

<!-- topic: orange -->
## It is still orange
- The photo is not developed yet: choose [Develop negative](app:command/convert).
- It is treated as a slide: choose [Treat as color negative](app:command/treatAsNegative), then develop it.
- The film base was sampled inside the picture: choose “Auto” in Conversion, or sample it again.

<!-- topic: blue-shadows -->
## Blue or green shadows
1. Use [Two-point grey](app:command/greyPair) on a dark grey and a light grey.
2. A thin negative has almost nothing in the shadows, so their colour is not reliable. Lower Blacks in [Tone](app:panel/tone) to let them go dark.
3. Add a little of the opposite colour to the shadows with [Three-way color grading](app:panel/grading).

<!-- topic: flat -->
## Grey and flat
1. See whether the [frame](app:panel/aperture) includes the film edge or the light, and choose [Fit to film frame](app:command/fitFrame).
2. Set Headroom back to 1.
3. Raise Contrast and lower Blacks in [Tone](app:panel/tone).
4. For black and white, choose a higher [Paper Grade](app:panel/monochrome).

<!-- topic: dark -->
## Too dark or too light
1. Move Exposure in [Tone](app:panel/tone).
2. If the roll jumps between light and dark, find the odd frames with [Roll consistency](app:command/consistency).
3. If the roll shares one range, dark frames stay dark. Choose [Separate film base and range](app:command/ownRange).

<!-- topic: sky -->
## The sky is plain white
1. Lower Highlights and Whites in [Tone](app:panel/tone).
2. Raise Headroom.
3. Darken only the sky with a linear gradient in a [local mask](app:panel/local).
4. Turn on [Clipping warning](app:command/clipping). If the copy itself was overexposed, only a new copy helps.

<!-- topic: bands -->
## Stripes and steps
- Even light and dark stripes usually come from a flickering light. Copy again with a slower shutter speed, and use [Check copy stand lighting](app:command/lightCheck).
- If a sky shows steps, use RAW or 16-bit TIFF files and not 8-bit JPEG.

<!-- topic: corners -->
## Dark or tinted corners
Add a [flat field](topic:flat-field) to the roll.

<!-- topic: wrong-frame -->
## The frame is wrong
1. Choose [Fit to film frame](app:command/fitFrame).
2. If it is still wrong, choose [Adjust aperture manually](app:command/editAperture) and drag the four edges.
3. Night scenes with dark edges are the hardest. Setting them by hand is quickest.

<!-- topic: soft -->
## Not sharp
While a photo loads, a small version is shown first, so wait a moment. Check the grain at [Actual pixels (100%)](app:command/actualPixels). If the grain is soft too, the copy was out of focus and has to be taken again.

<!-- topic: disabled -->
## The sliders do not move
- The photo is offline: see [Finding originals](topic:relink).
- The photo is locked: “Unlock” is at the top of the inspector.
- The photo is in the trash: restore it first.
- The photo is waiting to be developed: give it a moment.

<!-- topic: report -->
## Nothing helps
Choose [Reveal diagnostic log](app:command/revealLog) and attach the log to your report. It holds no names of photos or folders. It stays on your computer, and JNL never sends it by itself.
