# Dust and scratches
The easiest way is to blow the film clean before copying. JNL takes care of the rest.

<!-- topic: dust -->
## The dust brush
Press `Q` for the [Dust removal brush](app:command/heal).

- Click a speck. JNL repairs it with a similar part nearby.
- Drag along a scratch or a hair to repair it in one stroke.
- If the source does not fit, drag the dashed circle somewhere else.
- `[` and `]` change the brush size, and Delete removes the selected spot.
- Heal blends light and colour with the surroundings. Clone copies exactly.
- “Highlight dust and scratches” makes them easier to see.

Repairs belong to the film, so they stay in place when you rotate or crop later.

<!-- topic: detect-dust -->
## Automatic dust removal
Choose [Detect dust](app:command/detectDust). It works on several photos at once.

- If the scan has an infrared channel, JNL uses it to find dust and repairs it at once.
- Without infrared, dust and tiny highlights look alike. Orange dashed circles are proposals. Check them, delete the wrong ones and click “Apply proposals”.
- Check faint specks against a clear sky. To preserve stars, film grain and glints on water, JNL may skip nearby dust. Use the brush for any it misses.
- Silver black-and-white film blocks infrared light, so JNL then uses the normal way.

<!-- topic: fixed-dust -->
## The same place in every photo
That is dust on the camera, the lens or the light. [Dust in the same place](app:command/fixedDust) compares the photos of a roll and repairs it everywhere. It needs at least four different pictures.

<!-- topic: chroma-noise -->
## Coloured grain
“Colour noise reduction” softens coloured grain and keeps the detail and the grain in light and dark.
