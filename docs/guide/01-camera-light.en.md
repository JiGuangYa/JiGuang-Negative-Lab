# Copying film with a camera
A good copy saves work in every later step.

<!-- topic: copying -->
## What matters
1. Use one manual shutter speed, aperture and ISO for the whole roll. Do not use aperture priority or auto ISO. Dense and thin frames keep the same exposure because JNL corrects their brightness. If a frame is unusually dense, you may retake it longer with some rebate visible.
2. Set the exposure on clear film at the rebate or the gap between frames, never on the picture or bare light. Make it as bright as possible without clipping any colour. The camera histogram is made from its JPEG, so bring the green peak close to the right edge without touching it. Ignore a clipped red peak for orange clear film. Clipped sprocket holes do not matter. This differs a little by camera and film, so a bracketed test shot is the sure way to check.
3. Use any fixed white balance, RAW and base ISO.
4. Leave some rebate or a gap in every frame. JNL measures the film base there.
5. Use even, full-brightness light with good colour. Let it warm up, switch off room lights and mask bare light around the film to avoid flare.
6. Keep the camera parallel, focus manually on grain at the working aperture (about f/5.6–f/8), use a self-timer or remote, keep the film flat and blow dust clean.
7. Take one blank-light shot per setup for the flat field, and take it again after any change.
8. Keep frame order and do not touch the setup in the middle of a roll.

A small mark beside the frame number means that the copy is overexposed, underexposed or clearly softer than the rest of the roll. Point at it to see why.

<!-- topic: flat-field -->
## Flat field: dark corners
An uneven light or a lens that darkens its corners makes the edges dark or tinted. Take out the film and photograph the empty light with the same position, lens, aperture and focus. Then choose “Import lightbox” in [Flat field](app:panel/flatField) and turn on “Enable for roll”.

If you move the camera, the lens or the light, take a new one.

<!-- topic: light-check -->
## Check the light
After importing the empty light, choose [Check copy stand lighting](app:command/lightCheck). It looks at the brightness of corners and edges, colour, stripes and the exposure of each channel, and says what to improve.

Stripes usually come from a flickering light. Try a slower shutter speed or full brightness.

<!-- topic: copy-stand -->
## Save your copy stand
If your setup stays in place, save rotation, mirroring, RAW orientation, flat field and a first preset in [Copy stand settings](app:command/scanRigs). New rolls then use them.

<!-- topic: stitch -->
## Large film in several shots
If a 120 or 4×5 negative does not fit into one shot, or you want more detail, copy it in 2 to 9 shots and join them.

1. Keep the camera where it is and move only the film. Do not change exposure, white balance or focus.
2. Let neighbours overlap by at least a quarter, and keep the film flat.
3. After importing, select the shots and choose [Stitch Shots](app:command/stitch).

The result is a new TIFF beside the originals. The shots stay as they are, and batch conversion leaves them out. JNL only joins shots whose details really match. If they overlap too little or the film has moved, it says which shot to take again. Empty sky has no detail to compare, so let the overlap include something else.

<!-- topic: retakes -->
## Several shots of one frame
[Find retakes](app:command/retakes) puts the copies of one frame side by side and suggests the sharpest. Choose the one to keep; the others go to the trash.
