# Stitching shots of one frame

A small camera needs several shots for a 120 or 4x5 frame. JNL joins 2 to 9
overlapping shots into one new original. The same code (`Stitch*.swift`,
`Stitcher.swift`, `LinearTIFF.swift` in `JNLCore`) runs on macOS and Windows; only
reading the shots differs.

## How it works

1. **Reading.** Every shot is decoded at full size to linear light, with the flat field
   of its roll and nothing else. It goes to a scratch file with 16 bits per value, which
   the system pages in and out. Only one decoded shot is in memory at a time.
2. **Placing.** Phase correlation of the log density finds rough offsets between all
   pairs, with small turns up to 4.5 degrees. Then patches with detail in both directions
   are moved with subpixel least squares, from coarse to fine. One robust fit covers all
   shots: place, turn and a little scale per shot; tilt and lens distortion are shared,
   because the camera stays the same.
3. **Light.** One exposure per shot and channel, and a falloff that belongs to the camera,
   are measured where shots show the same film.
4. **Borders.** They run where the shots agree best. Fine detail changes over at once, so
   grain is not averaged; soft tones change over across a wide band. The picture is
   rendered in tiles of 512 pixels.
5. **File.** An uncompressed 16-bit TIFF in linear light with Rec. 2020 primaries and an
   ICC profile, beside the first shot. The description names the parts. The parts stay
   untouched; the library remembers which original they went into.

## Measured quality

The test film is a formula with detail from 3 to 170 pixels, so every shot and the result
can be compared with the truth. Shots of 480 x 320 to 3000 x 2000 pixels are shifted,
turned, darkened towards the corners by 0.3 to 0.4 stops, exposed up to 0.15 stops
differently and given noise. Measured on macOS with an optimised build:

| Measurement | Goal | Result |
| --- | --- | --- |
| Registration, two shots, 1.1 degrees, noise | < 0.3 px | 0.010 px worst |
| Registration, 2 x 2 shots with tilt and lens distortion, noise | < 0.3 px | 0.018 px worst |
| Registration, 2 x 2 shots of 3000 x 2000 | < 0.3 px | 0.014 px worst |
| Linearity of 16 px blocks, no noise | < 0.5 % | 0.04 % median, 0.12 % worst |
| Linearity of 16 px blocks, two shots, 1 % noise | noise included | 0.21 % median |
| Linearity of 16 px blocks, 2 x 2 shots of 3000 x 2000, 2 % noise | noise included | 0.40 % median, 1.9 % worst |
| ΔE00 of 8 px blocks in the overlap, no noise (single shot) | within the noise | 0.012 (0.010) median, 0.034 (0.031) p99 |
| ΔE00 of 8 px blocks in the overlap, 2 % noise (single shot) | within the noise | 0.115 (0.114) median, 0.381 (0.382) p99 |
| Noise in the overlap (single shot) | unchanged | 2.354 % (2.355 %) |
| Core Image reading the file, against its values | identical colour | 0.06 % worst |

The numbers come from a separate measuring program, not from the test suite.
`Tests/JNLCoreTests/StitchingTests.swift` keeps registration, linearity and the refusals
within their goals. It is portable and part of the suite of both platforms; so far it has
only been run on macOS. Reading the finished file with the Windows decoder has not been
measured either. No real camera shots were used.

## Limits

- All shots need the same size and camera orientation. Shots turned by 90 or 180 degrees
  are not recognised.
- Neighbours should overlap by a quarter. Below about 5 % they are refused.
- A light that falls off evenly from one side to the other looks like another exposure in
  the overlap. Only a flat field removes it for certain.
- Infrared channels are not carried over.
- The result is cut to the largest upright rectangle without gaps. Shots that leave more
  than a quarter of their area outside it are refused.
- Windows opens scans up to its working memory limit (about 100 megapixels). A larger
  result is reduced to that size, and the message says so.
