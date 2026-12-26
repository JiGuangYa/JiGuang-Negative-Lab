# Stitching shots of one frame

A small camera needs several shots for a 120 or 4x5 frame. JNL joins 2 to 9
overlapping shots into one new original. The same code (`Stitch*.swift`,
`Stitcher.swift`, `LinearTIFF.swift` in `JNLCore`) runs on macOS and Windows; only
reading the shots differs.

## How it works

1. **Reading.** Every shot is decoded at full size to linear light, with the flat field
   of its roll and nothing else. It goes to a scratch file with 16 bits per value, which
   the system pages in and out. Only one decoded shot is in memory at a time.
2. **Placing.** Correlation of the log density, by the phase and by all of it, finds up to
   ten likely offsets for every pair, with small turns up to 4.5 degrees. Then patches with
   detail in both directions are moved with subpixel least squares, from coarse to fine. One
   robust fit covers all shots: place, turn and a little scale per shot; tilt and lens
   distortion are shared, because the camera stays the same.
3. **Proof.** A wrong picture is worse than none. Up to 600 places of an overlap are
   compared where the film shows detail well above the noise. At least 70 % of them have to
   look the same and at most 12 % may show something else; different frames reach a few
   per cent. A place only counts if no other one has half as much proof, because rows of
   sprocket holes fit again one hole further on. The final fit has to pass once more at the
   finest level, with a typical distance below 0.3 pixels (1/8000 of the long edge for large
   sensors). Shots that fail are refused with a message that says what to do.
4. **Light.** One exposure per shot and channel, and a falloff that belongs to the camera,
   are measured where shots show the same film.
5. **Borders.** They run where the shots agree best. Fine detail changes over at once, so
   grain is not averaged; soft tones change over across a wide band. The picture is
   rendered in tiles of 512 pixels.
6. **File.** An uncompressed 16-bit TIFF in strips of 64 rows, in linear light with Rec. 2020 primaries and an
   ICC profile, beside the first shot. The description names the parts. The parts stay
   untouched; the library remembers which original they went into.

## Measured quality

The test film is generated in code, with detail from 3 to 170 pixels. The first three rows
and the pairs below come from

```sh
./scripts/test-core.sh --shared-only
```

which runs the whole set with an optimised build, in less than a minute. A plain
`swift test` compares only a few of the pairs, because a debug build is slow at it.

| Measurement | Goal | Result |
| --- | --- | --- |
| Registration, two shots, 1.1 degrees, noise | < 0.3 px | 0.010 px worst |
| Registration, 2 × 2 shots with tilt and lens distortion, noise | < 0.3 px | 0.018 px worst |
| Linearity of 16 px blocks, two shots, no noise | < 0.5 % | 0.037 % median, 0.112 % worst |
| 40 generated pairs that fit | ≥ 95 % joined | 40 joined |
| 49 generated pairs that do not | none joined | none joined |
| 4 shots of 45 megapixels, 129 megapixel result, M-series Mac | | 7 s, 1.0 GB at the peak |

The pairs that do not fit are other frames, also behind the same mask or with the same
sprocket holes, holes alone, plain sky, grain alone, and a second exposure of a scene in
which things moved.

Shots cut out of 35 camera scans of a colour negative roll, with random overlap, turn,
scale, lens, falloff, exposure and noise, are not part of the repository. In a run with
conditions that were not used while the rules were made, all 102 sets that fit were joined
(pairs, 2 × 2 and 3 × 3, worst error 0.06 px) and none of 148 pairs that do not. Between
neighbouring blocks of 24 pixels the finished pictures differ from the scan by at most 0.004
stops, in the overlap as much as inside one shot, so no seam shows.

On Windows, `aJoinedOriginalKeepsItsLight` writes such a file with known light and tints and
reads it back through the app's own decoder: every tone is within 1 %. That decoder clips at
the white of sRGB, so the brightness of a joined original is set to keep every sRGB channel
below it.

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
