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

If shutter speed or ISO varies, keep the aperture fixed and include at least three frames with clear film at the edge. When the base colour matches, JNL accounts for each scan’s exposure. A crop without an edge can borrow the base across exposures only if the camera settings agree with the measured edges and the scene lacks deep shadows. [Roll consistency](app:command/consistency) explains why some frames stay separate.

If one photo does not fit, choose [Separate film base and range](app:command/ownRange) for it.

<!-- topic: headroom -->
## Headroom
Fog, dull days and night scenes contain no white, and forcing one looks wrong. With Headroom above 1, the lightest part is not raised to pure white. [Set headroom from roll](app:command/rollHeadroom) looks at the other photos of the roll.

<!-- topic: density -->
## Was the film exposed well?
[Negative Density](app:command/negativeHealth) tells you whether a negative is thin, normal or dense, which helps with the next roll. The [Densitometer](app:command/densitometer) reads density and zone anywhere in the photo.
