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

The test film is generated in code, with detail from 3 to 170 pixels. The two measurements
below were made on macOS with the final code by running

```sh
swift test --filter 'StitchingTests/twoTurnedShadedNoisyShotsFitTogether|StitchingTests/lensAndTiltOfASmallGridAreFound'
```

| Measurement | Goal | Result |
| --- | --- | --- |
| Registration, two shots, 1.1 degrees, noise | < 0.3 px | 0.0097 px worst |
| Registration, 2 × 2 shots with tilt and lens distortion, noise | < 0.3 px | 0.0177 px worst |
| Linearity of 16 px blocks, two shots, no noise | < 0.5 % | 0.037 % median, 0.112 % worst |

The generated rejection corpus contains 40 fitting pairs and 40 pairs from unrelated,
repeated or featureless frames. The corpus command is

```sh
swift test --filter 'StitchingTests/generatedPairCorpusKeepsFalseJoinsOut'
```

It accepted 40 of 40 fitting pairs and refused 40 of 40 non-fitting pairs. Full ΔE00 seam
measurements, a 4 × 45 megapixel peak-memory run, and a Windows decoder colour comparison
were not run.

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
