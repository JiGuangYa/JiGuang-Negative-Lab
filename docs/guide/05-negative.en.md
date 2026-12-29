# Developing and the film base
Colour negative film has an orange mask. Developing measures that orange, removes it and turns light into dark.

<!-- topic: base -->
## The film base decides the colour
The film base is clear film that was never exposed, between the frames and at the edge. JNL looks for it by itself.

- If it cannot be found, [Conversion](app:panel/conversion) says so. Click “Dmin base”, then an unexposed edge outside the frame.
- Do not click a sprocket hole or the bare light. There is no film there.
- “Sync to roll” uses this film base for the whole roll. The roll must be copied with the same light and exposure.
- “Auto” removes the manual sample.

<!-- topic: convert -->
## One photo, several, or a roll
- [Develop negative](app:command/convert) works on the photos you selected.
- [Develop all](app:command/batch) works on every photo you can see.
- Developed, locked and offline photos and slides are skipped, and JNL says how many.
- You can adjust finished photos while the others are still being developed.

An update of JNL never changes photos you have already developed. To use the newest method, choose [Reanalyze aperture and film base](app:command/reanalyze).

<!-- topic: shared-range -->
## One film base and range for a roll
Normally every photo is measured by itself, so a night scene and a snow scene both get full contrast. To keep the differences you saw, for example in a series with changing light, choose [Share film base and range across roll](app:command/sharedRange).

If shutter speed or ISO changes between frames, keep the light and aperture fixed. Include at least three frames with clear film at the edge. JNL checks colour and exposure separately. Each check needs agreement from at least three borders and 60% of the measured frames with borders. A visible edge gives the frame its own base brightness. With sharing on, a crop can join if its exposure can be verified from shutter speed and ISO. Its estimated brightness may be less precise. [Roll consistency](app:command/consistency) lists skipped frames and explains why.

With sharing off, automatic development borrows a base across different exposures only for scenes without deep shadows, to keep blacks from turning grey.

If one photo does not fit, choose [Separate film base and range](app:command/ownRange) for it.

<!-- topic: headroom -->
## Headroom
Fog, dull days and night scenes contain no white, and forcing one looks wrong. With Headroom above 1, the lightest part is not raised to pure white. [Set headroom from roll](app:command/rollHeadroom) looks at the other photos of the roll.

<!-- topic: density -->
## Was the film exposed well?
[Negative Density](app:command/negativeHealth) tells you whether a negative is thin, normal or dense, which helps with the next roll. The [Densitometer](app:command/densitometer) reads density and zone anywhere in the photo.

<!-- topic: exposure-bracket -->
## Recovering a dense negative from exposure brackets
Select two or three whole scans of the same negative and choose [Combine exposure bracket](app:command/exposureBracket). The review lists each file identity before any write. JNL registers small translations and rotations, measures scene-linear exposure ratios from reliable overlap, and keeps unclipped detail from every capture. It refuses unrelated, moved, flat, dim, clipped, incompatible or same-exposure scans and leaves the originals and their edits unchanged. The result is one 16-bit scene-linear TIFF accepted by the normal develop, print and export paths.
