# Portable render parity

JNLRender consumes a decoded negative and returns pixels for a display or an
encoder. It depends only on JNLCore, Foundation and Dispatch. The macOS app
continues to use ImagePipeline. The comparison below exercises both engines
from the same immutable Float32 buffer on an Apple M4, macOS 27.3 (26C60),
Apple Swift 6.4.4.

## Calling the renderer

| Boundary | Contract |
|---|---|
| Decoder → `LinearImage` | Packed, finite, unassociated Float32 RGBA in extended linear sRGB, D65. The first pixel is the upper left. Keep negative and super-white components. The photographic subject is opaque. Supply scanner IR in a separate top-first Float plane. |
| File / decoder helpers | `LinearImage.readPixmap` reads top-first encoded P6 or bottom-first PF/Pf with scale and endianness. For 8-bit input use `LinearImage(_:encodedIn:alphaIsInfrared:)`. For other precisions apply `RGBColor.decode` to each encoded channel, then `RGBColor.linearSRGB(_:from:)`. Use the platform colour manager for embedded profiles outside the three built-ins. |
| Sensor and scan | The decoder supplies the raster in saved source coordinates. For RAW set `healInput`, `rawSourceOrientation`, `rawOrientationFlag`, `captureSignature` and, for draft decodes, the EXIF-oriented native dimensions. Sensor-coordinate RAW retains the sensor axes. Legacy RAW uses the old twice-oriented raster. Disable automatic lens correction when building or using RAW flat fields. |
| Source → analysis | `sourceCrop`, aperture, local masks, repairs, IR search areas and sample points start at the **bottom left**. The flat field belongs to the full scan. Apply it before taking the integral virtual frame. All following source coordinates are relative to that frame. |
| Display | `RenderRect` detail viewports and the final picture crop are normalized **top left**. `RenderInfo.rect` and `fullSize` describe actual coverage, including integral expansion. `detailWindow` adds a quarter-viewport margin on each side. `covers` checks the pan and resolution tolerances. Detail keeps full-frame coordinates and draws only requested pixels, within the 4096² regional or 64 Mi-pixel full-image limit. |
| Output | `RenderedPixels.data` contains top-first, tightly packed RGBA. Previews are associated Display P3 RGBA8. Exports are opaque, with little-endian UInt16 for TIFF16. JPEG consumes eight-bit RGB after dropping the opaque alpha. Embed `ICCProfile.data(for: image.colorSpace)`. |

Pass a value snapshot in `RenderRequest`, including conversion state,
adjustments, saved analysis with any manual aperture, flat-field profile,
roll reference and scan session, and the selected `CubeLUT`. Use
`Renderer.render` for synchronous rendering or keep one `PreviewRenderer`
actor per view. Its async `render` cancels the older task and rejects
superseded results. Cancellation is cooperative between row bands, repairs
and measurement passes. The caller owns decoded-source identity and should
replace a snapshot if the linked file changes.

A preview also returns a histogram and a thumbnail from its materialized
display pixels. The standalone thumbnail renders directly from the scan.
A missing requested LUT sets `info.missingStep` on a preview or thumbnail
and suppresses `analysisToSave`. Exports and detail draws reject an
incomplete pipeline. Set `allowDetailFallback` explicitly to permit an
incomplete zoom image. Invalid decoder buffers, malformed cubes, invalid
regions and incompatible calibration maps throw. The density developer's
legacy branch for invalid density anchors follows the shipping kernel.

For a full export, consume each row band synchronously and release it before
the next callback. The first argument is the zero-based top row. A thrown
encoder error stops delivery. The convenience `render` method collects the
whole result and has a higher memory cost.

```swift
var request = RenderRequest(source: decoded, adjustments: settings, analysis: savedAnalysis)
request.target = .export(.archivalTIFF)
let info = try Renderer.streamExport(request, tileRows: 128) { firstRow, band in
    try encoder.write(firstRow: firstRow, bytes: band.data, bytesPerRow: band.rowBytes)
}
```

## Measurement and development

* Flat-field gains extrapolate one cell beyond each edge in log₂ EV, clamp
  to the core compensation limit and exponentiate before bilinear sampling.
  `makeFlatFieldProfile` and `validateFlatFieldProfile` accept decoded
  originals. `analyzeFilmStrip` ignores child crops and edits. It keeps at
  least 96 samples across a strip when the 8192-pixel cap allows it.
* `Renderer.analyze` measures afresh. Rendering and neutral WB reuse a
  current analysis unless forced, missing required statistics or invalidated
  by flat-field or applicable roll-base changes, including removal. Preserve
  the manual aperture. Both the 128×96 linear RGBA8 aperture raster and the
  256×192 Float32 density raster read the unhealed image, top row first.
  ImagePipeline reopens some file-backed sources to prevent lazy decoder
  corruption. Here both reads use the same immutable decoded memory.
* `sampleDensityReference` and `sampleLinearPatches` use trimmed linear
  means. `sampleNeutralWhiteBalance` uses the repaired, developed positive
  before global controls. On the impulse probe, CIAreaAverage over
  [126.25, 130.75) returned 0.333252 for one lit column. It included the
  three whole columns. A fractional interval containing no whole pixel
  produced an empty extent. The sampler reproduces the inward rounding and
  converts the average to eight-bit sRGB.
* `suggestHealSource` and `detectDust` operate in bottom-left coordinates.
  Resample the independent IR plane alongside the visible image, leaving
  IR untouched by gains and repairs. Visible detections require review.
  Repairs run in order through JNLCore's HealSpotRenderer with sparse 32²
  pages, including overlapping source and destination regions.
* DensityDevelopmentProfile resolves roll, manual and ColorChecker anchors.
  The coupled case uses its matrix and slope math directly. The separable
  case tabulates development on a square-root signal grid. Legacy inversion
  retains its early matte. The positive passes through WB, exposure,
  recovery, colour controls, levels, temperature/tint, local radial masks,
  grading, cube and skin protection. Density mode composites the edge last.
  A retained film edge uses a perspective crop mask. Otherwise take the
  inward-rounded aperture, then turns, flip, geometry and final picture crop.

## Measuring Core Image

Run on a Metal-capable Mac from the repository root. Both script modes
create isolated JNL paths and a unique defaults suite. In a shared validation
environment acquire the same GPU validation lock used by the other batches
around each script invocation.

```sh
nice -n 10 swift test --filter JNLRenderTests
nice -n 10 swift run -c release jnl-render-bench
nice -n 10 swift run -c release jnl-render-bench --roll
./scripts/portable-render-parity.sh --probe
./scripts/portable-render-parity.sh
```

`--probe` renders ramps, a 65³ RGB grid, steps, repeated noise, an impulse,
stripes, transforms and colour patches to RGBAf. The context uses a Metal
device, linear sRGB working space, Display P3 output and disabled intermediate
caching. `Tests/PortableResiduals.swift` calls the portable inner loops and
prints absolute **linear-channel** residuals. The script regenerates and
byte-compares `Responses.swift` in a temporary directory. The table uses
Base64 so a clean Swift build does not compile a million individual byte
expressions. A changed OS fit needs review before replacing it.

| Model and input | Mean absolute | p99 | Maximum |
|---|---:|---:|---:|
| Exposure +0.25 EV | 1.86e-9 | 2.24e-8 | 2.24e-8 |
| Desaturation | 3.73e-9 | 2.98e-8 | 2.98e-8 |
| Contrast 1.3, saturation 1.4, brightness 0.03 | 2.84e-8 | 2.38e-7 | 2.38e-7 |
| Temperature, intermediate tint values | 0.0000230 | 0.0000975 | 0.0001392 |
| Highlight atlas in [0,1], twenty amounts | 5.96e-8 | 7.15e-7 | 0.00000358 |
| Shadows −0.5, 65³ | 0.0000260 | 0.001197 | 0.001941 |
| Shadows +0.15, 65³ | 0.0000676 | 0.000213 | 0.000236 |
| Shadows +0.5, 65³ | 0.000426 | 0.001106 | 0.002041 |
| Shadows +1, 65³ | 0.001065 | 0.002460 | 0.006474 |
| Highlights −0.2 and shadows +0.15, 65³ | 0.0000667 | 0.000212 | 0.000237 |
| Highlights −0.5 and shadows +0.5, 65³ | 0.000409 | 0.001104 | 0.002041 |
| Levels | 0.000134 | 0.000606 | 0.000805 |
| LUT domain transfer and matrix | 6.20e-8 | 3.58e-7 | 0.00000108 |
| Bounded 5³ LUT | 0.0000663 | 0.000545 | 0.000951 |
| Rectangular blend mask and quarter-turn plus mirror | 0 | 0 | 0 |
| Lanczos, six scales from 1/8 to 15/16 | 0.000140 | 0.000937 | 0.007659 |
| ICC v2 via ColorSync vs three system spaces | 0.0000198 | 0.000154 | 0.000155 |

### Fitted behaviour and limits

* Exposure multiplies by 2^EV. CIColorControls interpolates saturation about
  luminance with weights (0.2125, 0.7154, 0.0721), then applies contrast
  around 0.5 and adds brightness. Legacy brightness is 0.035 times the sum
  of whites and blacks. Levels use the JNLCore encoded-domain curve over
  [−1, 3], tabulating its return to linear light.
* **CIHighlightShadowAdjust had default inputRadius 0 on this OS.** The
  pipeline leaves that parameter unset. Constant regions stayed flat up to
  both sides of the step. With the default JNL recovery settings all 3,631
  occurrences of grey 0.12 amid different neighbours returned exactly
  0.13232002. The measured implementation therefore uses a point operation.
  Recheck this assumption if the system filter or its default radius changes.
* For highlight recovery let `a = clamp(−highlights, 0, 1)` and `m = max(R,G,B)`.
  Move each positive channel x towards
  `A(a) x^(1+a) + min(0, a(0.03−0.1a))` with weight
  `m u smoothstep(0.2,0.8,u)`, where `u = min(1, sqrt(m))`.
  Interpolate A from 0.05-spaced knots. Shadows add offsets measured on
  a quadratic 17³ grid for 41 slider values. Tetrahedral interpolation
  follows the neutral diagonal, with linear interpolation between amounts.
  The white endpoint gives the contrast multiplier for combined recovery.
  Above unity the shadow correction extends about 0.5 along the measured
  chromatic direction. Extreme signals and high shadow amounts are less
  constrained than the default look.
* Temperature and tint form a linear 3×3 matrix from measured primary
  responses. Bilinear interpolation covers ±2000 K relative to 6500 K and
  ±100 tint in 100 K and 10-unit steps. Cube domains rescale encoded sRGB.
  Bounded tables use UNORM8 knots, 1/256-cell coordinates and trilinear
  interpolation. Extended tables keep floating point knots.
* Affine analysis uses independent powers of two per axis, top-first phase,
  truncated half stores and rounded half reads. Preview minification samples
  the negative at two-pixel centres before further reduction. Deep smooth
  blocks can share a transform when the absolute spread is below 0.024 and
  the relative spread is at most 40%, away from aperture boundaries and
  spatial edits. This approximation can vary with texture and edit strength.
  A materialized preview's first texture fetch interpolates encoded bytes,
  then further reductions use linear light. Fractional coverage at the
  enclosing raster edge is approximate.
* Quarter-turns and horizontal flips preserve the signed transformed origin.
  GeometryCorrection supplies the inverse projective mapping and rotation.
  Floor both dimensions after the centered automatic crop. Evaluate the
  perspective mask at the transformed sample centre to keep its edge sharp.
  Resized exports use separable, normalized Lanczos-3 with clamped borders,
  destination-centred taps and strip halos in absolute coordinates. The
  long-edge limit never enlarges the source.
* All three RGB spaces use D65. Display P3 and sRGB use the piecewise sRGB
  transfer. Adobe RGB (1998) uses exponent 563/256. Profile colorants use
  a Bradford-adapted D50 PCS. ColorSync read the emitted v2.4 profiles and
  converted black, white, primaries and a mixed patch to extended linear
  sRGB. The procedure compares uncompressed encoder input. Container
  metadata, JPEG compression and platform-specific RAW decoding are outside
  this comparison.

## Comparison protocol

The diagnostic shares the scenarios in `Tests/JNLRenderDigest.swift`,
including both pinned CC0 previews. It compiles a temporary extension
beside the unmodified ImagePipeline source, feeds the same decoded linear
pixels to both renderers and uses the shipping Metal kernels. Model paths
are grouped at the top of the script for the JNLStudio migration. The
optional private camera RAW paths are deliberately unset.

The matrix covers synthetic strips, ColorChecker calibration, flat field,
legacy and density conversion, manual refresh, roll reference, heal and
clone, IR patches, WB, grading, both local exposure models, skin protection,
default and custom cube domains, tone versions, border modes, all built-in
presets and stock suggestions, all crop ratios, turns, flips, straighten and
keystone. Each gets a preview, its companion thumbnail, a standalone
thumbnail, a native detail region and nine export rasters. A resized TIFF
exercises Lanczos. The 24 MP benchmark input adds a preview, both thumbnails
and two native detail rectangles with different pixel rounding.

Each output must have identical dimensions, mean CIEDE2000 ≤ 1.0 and
nearest-rank p99 ≤ 3.0. Decode each destination transfer, transform to
linear sRGB with extended components, then XYZ and CIELAB relative to D65.
Measure the displayed premultiplied RGB including partially covered edges.
The preview histogram uses a 256×160 sample of the displayed P3 image,
64 bins per channel, square root and shared peak normalization. Undo the
square root and normalize channel totals before comparing bins. Every bin
must be within one percentage point of its reference frequency.

A full run prints the table below, replaces only the measurements section
and exits nonzero for a missed budget, a missing step or no comparisons.
Use `--quick` for interactive outputs and the resize check. Optional
scenario prefixes restrict diagnostic runs. Setting `JNL_PARITY_DUMP` to
an existing scratch directory saves top-first raw portable and reference
pixels for inspection. Filtered runs leave this report unchanged.

On the recorded matrix, **851 comparisons passed**. The worst mean was
0.2145 (Ektar IR repairs, preview), the worst p99 was 1.2036 (ColorChecker
density, Adobe RGB TIFF8) and the largest bin difference was 0.6250
percentage points (24 MP preview). These figures describe the listed
fixtures. The budget leaves room for quantization, detector and spatial
resampling differences on other images.

## Performance protocol

`jnl-render-bench` constructs a 6000×4000 Float32 negative with an orange
mask, smooth density gradients and deterministic channel noise. It measures
five runs per target after decoding and initial analysis. The default edits
include density development, exposure +0.25 EV, contrast +0.08, highlights
−0.2, shadows +0.15, whites +0.08, blacks −0.06, temperature +200 K and
tint +5. The preview timing includes its companion thumbnail and histogram.
The 2560×1440 detail is at native resolution. The export timing includes
quantizing and consuming 192,000,000 bytes. It excludes encoding and disk I/O.

The M4 median budgets are 150 ms for the 1600-pixel preview, 120 ms for
detail, 30 ms for the 240-pixel thumbnail and 4000 ms for the full Display
P3 TIFF16 raster. Peak growth above the resident source must stay below
1.2 GB. On macOS `--roll` reports process peak RSS growth at frames 1, 6,
12, 18 and 24 while reusing the resident source and varying the exposure.
Each synchronous callback counts then releases its pixels. Worker storage
is bounded by the output band, Lanczos halo, one native line per worker
during resize, sparse repair pages and transfer tables. The 24 MP timings
describe the typical edit case. Fresh analysis, high-frequency textures,
many masks, geometric warps or coupled chart calibration can add work.

The branch-only Windows benchmark uses the same executable under Swift
6.3.2 on a four-vCPU Windows Server 2022 runner. The
[reference run](https://github.com/JiGuangYa/JiGuang-Negative-Lab/actions/runs/50587411495)
measured 640.09 ms, 636.96 ms, 47.43 ms and 3687.13 ms respectively.
This host is slower than the interactive M4 budgets. Measure the actual
Windows UI on target hardware, including decoding and presentation.

## Measurements

| Scenario | Output | Dimensions | Mean ΔE00 | p99 | Max bin Δ (pp) | Result |
|---|---|---|---:|---:|---:|---|
| sweep-density-edge | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| sweep-density-edge | preview thumb | 240×160 | 0.1234 | 0.8972 | — | pass |
| sweep-density-edge | detail | 279×164 | 0.0195 | 0.4332 | — | pass |
| sweep-density-edge | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| sweep-density-edge | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| sweep-density-edge | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| sweep-density-edge | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| sweep-density-edge | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| sweep-density-edge | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| sweep-density-edge | TIFF16 displayP3 | 480×320 | 0.0103 | 0.0729 | — | pass |
| sweep-density-edge | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| sweep-density-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| sweep-density-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0145 | 0.0791 | — | pass |
| sweep-density-edge | Lanczos | 320×213 | 0.0217 | 0.0663 | — | pass |
| sweep-density-edge | sharpen screen | 320×213 | 0.0309 | 0.0863 | — | pass |
| sweep-density-edge | sharpen glossy | 480×320 | 0.0154 | 0.0713 | — | pass |
| sweep-density-edge | sharpen matte | 480×320 | 0.0167 | 0.0823 | — | pass |
| sweep-density-edge | sheet border | 531×397 | 0.0138 | 0.4689 | — | pass |
| sweep-density-edge | sheet portrait | 512×640 | 0.0104 | 0.0782 | — | pass |
| sweep-density-edge | sheet square | 500×500 | 0.0167 | 0.5338 | — | pass |
| sweep-density-edge | sheet instant | 420×344 | 0.0154 | 0.0980 | — | pass |
| sweep-density-charcoal-edge | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| sweep-density-charcoal-edge | preview thumb | 240×160 | 0.1193 | 0.7831 | — | pass |
| sweep-density-charcoal-edge | detail | 279×164 | 0.0195 | 0.4332 | — | pass |
| sweep-density-charcoal-edge | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| sweep-density-charcoal-edge | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| sweep-density-charcoal-edge | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| sweep-density-charcoal-edge | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| sweep-density-charcoal-edge | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| sweep-density-charcoal-edge | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| sweep-density-charcoal-edge | TIFF16 displayP3 | 480×320 | 0.0102 | 0.0729 | — | pass |
| sweep-density-charcoal-edge | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| sweep-density-charcoal-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| sweep-density-charcoal-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0140 | 0.0791 | — | pass |
| sweep-legacy-edge | preview | 480×320 | 0.0154 | 0.5032 | 0.0928 | pass |
| sweep-legacy-edge | preview thumb | 240×160 | 0.0991 | 0.9139 | — | pass |
| sweep-legacy-edge | detail | 279×164 | 0.0226 | 0.5181 | — | pass |
| sweep-legacy-edge | thumb | 240×160 | 0.0145 | 0.4978 | — | pass |
| sweep-legacy-edge | JPEG sRGB | 480×320 | 0.0147 | 0.4610 | — | pass |
| sweep-legacy-edge | TIFF8 sRGB | 480×320 | 0.0147 | 0.4610 | — | pass |
| sweep-legacy-edge | TIFF16 sRGB | 480×320 | 0.0098 | 0.0790 | — | pass |
| sweep-legacy-edge | JPEG displayP3 | 480×320 | 0.0154 | 0.5032 | — | pass |
| sweep-legacy-edge | TIFF8 displayP3 | 480×320 | 0.0154 | 0.5032 | — | pass |
| sweep-legacy-edge | TIFF16 displayP3 | 480×320 | 0.0100 | 0.0835 | — | pass |
| sweep-legacy-edge | JPEG adobeRGB1998 | 480×320 | 0.0175 | 0.5229 | — | pass |
| sweep-legacy-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0175 | 0.5229 | — | pass |
| sweep-legacy-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0112 | 0.0853 | — | pass |
| sweep-creative | preview | 480×320 | 0.0366 | 0.7292 | 0.1343 | pass |
| sweep-creative | preview thumb | 240×160 | 0.1325 | 0.9368 | — | pass |
| sweep-creative | detail | 279×164 | 0.0435 | 0.5814 | — | pass |
| sweep-creative | thumb | 240×160 | 0.0283 | 0.7014 | — | pass |
| sweep-creative | JPEG sRGB | 480×320 | 0.0319 | 0.6169 | — | pass |
| sweep-creative | TIFF8 sRGB | 480×320 | 0.0319 | 0.6169 | — | pass |
| sweep-creative | TIFF16 sRGB | 480×320 | 0.0254 | 0.1596 | — | pass |
| sweep-creative | JPEG displayP3 | 480×320 | 0.0366 | 0.7292 | — | pass |
| sweep-creative | TIFF8 displayP3 | 480×320 | 0.0366 | 0.7292 | — | pass |
| sweep-creative | TIFF16 displayP3 | 480×320 | 0.0255 | 0.1604 | — | pass |
| sweep-creative | JPEG adobeRGB1998 | 480×320 | 0.0321 | 0.6437 | — | pass |
| sweep-creative | TIFF8 adobeRGB1998 | 480×320 | 0.0321 | 0.6437 | — | pass |
| sweep-creative | TIFF16 adobeRGB1998 | 480×320 | 0.0282 | 0.1589 | — | pass |
| sweep-legacy-creative | preview | 480×320 | 0.0442 | 0.9232 | 0.5005 | pass |
| sweep-legacy-creative | preview thumb | 240×160 | 0.1228 | 0.9232 | — | pass |
| sweep-legacy-creative | detail | 279×164 | 0.0471 | 0.6459 | — | pass |
| sweep-legacy-creative | thumb | 240×160 | 0.0724 | 0.9232 | — | pass |
| sweep-legacy-creative | JPEG sRGB | 480×320 | 0.0360 | 0.6377 | — | pass |
| sweep-legacy-creative | TIFF8 sRGB | 480×320 | 0.0360 | 0.6377 | — | pass |
| sweep-legacy-creative | TIFF16 sRGB | 480×320 | 0.0310 | 0.1629 | — | pass |
| sweep-legacy-creative | JPEG displayP3 | 480×320 | 0.0442 | 0.9232 | — | pass |
| sweep-legacy-creative | TIFF8 displayP3 | 480×320 | 0.0442 | 0.9232 | — | pass |
| sweep-legacy-creative | TIFF16 displayP3 | 480×320 | 0.0305 | 0.1624 | — | pass |
| sweep-legacy-creative | JPEG adobeRGB1998 | 480×320 | 0.0339 | 0.6604 | — | pass |
| sweep-legacy-creative | TIFF8 adobeRGB1998 | 480×320 | 0.0339 | 0.6604 | — | pass |
| sweep-legacy-creative | TIFF16 adobeRGB1998 | 480×320 | 0.0304 | 0.1625 | — | pass |
| sweep-linear-local | preview | 480×320 | 0.0152 | 0.5083 | 0.1392 | pass |
| sweep-linear-local | preview thumb | 240×160 | 0.0993 | 0.8619 | — | pass |
| sweep-linear-local | detail | 279×164 | 0.0157 | 0.4043 | — | pass |
| sweep-linear-local | thumb | 240×160 | 0.0152 | 0.4832 | — | pass |
| sweep-linear-local | JPEG sRGB | 480×320 | 0.0130 | 0.4593 | — | pass |
| sweep-linear-local | TIFF8 sRGB | 480×320 | 0.0130 | 0.4593 | — | pass |
| sweep-linear-local | TIFF16 sRGB | 480×320 | 0.0089 | 0.0679 | — | pass |
| sweep-linear-local | JPEG displayP3 | 480×320 | 0.0152 | 0.5083 | — | pass |
| sweep-linear-local | TIFF8 displayP3 | 480×320 | 0.0152 | 0.5083 | — | pass |
| sweep-linear-local | TIFF16 displayP3 | 480×320 | 0.0097 | 0.0736 | — | pass |
| sweep-linear-local | JPEG adobeRGB1998 | 480×320 | 0.0195 | 0.5781 | — | pass |
| sweep-linear-local | TIFF8 adobeRGB1998 | 480×320 | 0.0195 | 0.5781 | — | pass |
| sweep-linear-local | TIFF16 adobeRGB1998 | 480×320 | 0.0140 | 0.0802 | — | pass |
| sweep-flat-field | preview | 480×320 | 0.0400 | 0.5004 | 0.1172 | pass |
| sweep-flat-field | preview thumb | 240×160 | 0.1156 | 0.6895 | — | pass |
| sweep-flat-field | detail | 279×164 | 0.0270 | 0.4524 | — | pass |
| sweep-flat-field | thumb | 240×160 | 0.0325 | 0.4803 | — | pass |
| sweep-flat-field | JPEG sRGB | 480×320 | 0.0360 | 0.4595 | — | pass |
| sweep-flat-field | TIFF8 sRGB | 480×320 | 0.0360 | 0.4595 | — | pass |
| sweep-flat-field | TIFF16 sRGB | 480×320 | 0.0316 | 0.1408 | — | pass |
| sweep-flat-field | JPEG displayP3 | 480×320 | 0.0400 | 0.5004 | — | pass |
| sweep-flat-field | TIFF8 displayP3 | 480×320 | 0.0400 | 0.5004 | — | pass |
| sweep-flat-field | TIFF16 displayP3 | 480×320 | 0.0329 | 0.1652 | — | pass |
| sweep-flat-field | JPEG adobeRGB1998 | 480×320 | 0.0444 | 0.5318 | — | pass |
| sweep-flat-field | TIFF8 adobeRGB1998 | 480×320 | 0.0444 | 0.5318 | — | pass |
| sweep-flat-field | TIFF16 adobeRGB1998 | 480×320 | 0.0381 | 0.1608 | — | pass |
| heal-far | preview | 480×320 | 0.0174 | 0.5453 | 0.1611 | pass |
| heal-far | preview thumb | 240×160 | 0.1248 | 0.8265 | — | pass |
| heal-far | detail | 279×164 | 0.0208 | 0.4271 | — | pass |
| heal-far | thumb | 240×160 | 0.0186 | 0.5266 | — | pass |
| heal-far | JPEG sRGB | 480×320 | 0.0142 | 0.4796 | — | pass |
| heal-far | TIFF8 sRGB | 480×320 | 0.0142 | 0.4796 | — | pass |
| heal-far | TIFF16 sRGB | 480×320 | 0.0099 | 0.0681 | — | pass |
| heal-far | JPEG displayP3 | 480×320 | 0.0174 | 0.5453 | — | pass |
| heal-far | TIFF8 displayP3 | 480×320 | 0.0174 | 0.5453 | — | pass |
| heal-far | TIFF16 displayP3 | 480×320 | 0.0115 | 0.0718 | — | pass |
| heal-far | JPEG adobeRGB1998 | 480×320 | 0.0206 | 0.5579 | — | pass |
| heal-far | TIFF8 adobeRGB1998 | 480×320 | 0.0206 | 0.5579 | — | pass |
| heal-far | TIFF16 adobeRGB1998 | 480×320 | 0.0158 | 0.0778 | — | pass |
| heal-diagonal | preview | 480×320 | 0.0159 | 0.4238 | 0.1172 | pass |
| heal-diagonal | preview thumb | 240×160 | 0.1037 | 0.6803 | — | pass |
| heal-diagonal | detail | 279×164 | 0.0189 | 0.4096 | — | pass |
| heal-diagonal | thumb | 240×160 | 0.0217 | 0.4279 | — | pass |
| heal-diagonal | JPEG sRGB | 480×320 | 0.0139 | 0.3883 | — | pass |
| heal-diagonal | TIFF8 sRGB | 480×320 | 0.0139 | 0.3883 | — | pass |
| heal-diagonal | TIFF16 sRGB | 480×320 | 0.0111 | 0.0719 | — | pass |
| heal-diagonal | JPEG displayP3 | 480×320 | 0.0159 | 0.4238 | — | pass |
| heal-diagonal | TIFF8 displayP3 | 480×320 | 0.0159 | 0.4238 | — | pass |
| heal-diagonal | TIFF16 displayP3 | 480×320 | 0.0124 | 0.0882 | — | pass |
| heal-diagonal | JPEG adobeRGB1998 | 480×320 | 0.0189 | 0.4481 | — | pass |
| heal-diagonal | TIFF8 adobeRGB1998 | 480×320 | 0.0189 | 0.4481 | — | pass |
| heal-diagonal | TIFF16 adobeRGB1998 | 480×320 | 0.0169 | 0.0873 | — | pass |
| heal-overlap | preview | 480×320 | 0.0178 | 0.5467 | 0.1660 | pass |
| heal-overlap | preview thumb | 240×160 | 0.1253 | 0.8265 | — | pass |
| heal-overlap | detail | 279×164 | 0.0208 | 0.4271 | — | pass |
| heal-overlap | thumb | 240×160 | 0.0187 | 0.5368 | — | pass |
| heal-overlap | JPEG sRGB | 480×320 | 0.0146 | 0.4796 | — | pass |
| heal-overlap | TIFF8 sRGB | 480×320 | 0.0146 | 0.4796 | — | pass |
| heal-overlap | TIFF16 sRGB | 480×320 | 0.0101 | 0.0689 | — | pass |
| heal-overlap | JPEG displayP3 | 480×320 | 0.0178 | 0.5467 | — | pass |
| heal-overlap | TIFF8 displayP3 | 480×320 | 0.0178 | 0.5467 | — | pass |
| heal-overlap | TIFF16 displayP3 | 480×320 | 0.0116 | 0.0721 | — | pass |
| heal-overlap | JPEG adobeRGB1998 | 480×320 | 0.0212 | 0.5728 | — | pass |
| heal-overlap | TIFF8 adobeRGB1998 | 480×320 | 0.0212 | 0.5728 | — | pass |
| heal-overlap | TIFF16 adobeRGB1998 | 480×320 | 0.0160 | 0.0783 | — | pass |
| heal-edges | preview | 480×320 | 0.0275 | 0.6071 | 0.5713 | pass |
| heal-edges | preview thumb | 240×160 | 0.1627 | 0.9256 | — | pass |
| heal-edges | detail | 279×164 | 0.0360 | 0.6156 | — | pass |
| heal-edges | thumb | 240×160 | 0.0289 | 0.6418 | — | pass |
| heal-edges | JPEG sRGB | 480×320 | 0.0217 | 0.4905 | — | pass |
| heal-edges | TIFF8 sRGB | 480×320 | 0.0217 | 0.4905 | — | pass |
| heal-edges | TIFF16 sRGB | 480×320 | 0.0228 | 0.0722 | — | pass |
| heal-edges | JPEG displayP3 | 480×320 | 0.0275 | 0.6071 | — | pass |
| heal-edges | TIFF8 displayP3 | 480×320 | 0.0275 | 0.6071 | — | pass |
| heal-edges | TIFF16 displayP3 | 480×320 | 0.0207 | 0.0738 | — | pass |
| heal-edges | JPEG adobeRGB1998 | 480×320 | 0.0401 | 0.7829 | — | pass |
| heal-edges | TIFF8 adobeRGB1998 | 480×320 | 0.0401 | 0.7829 | — | pass |
| heal-edges | TIFF16 adobeRGB1998 | 480×320 | 0.0227 | 0.0750 | — | pass |
| heal-224 | preview | 480×320 | 0.0174 | 0.5425 | 0.1611 | pass |
| heal-224 | preview thumb | 240×160 | 0.1244 | 0.8265 | — | pass |
| heal-224 | detail | 279×164 | 0.0209 | 0.4289 | — | pass |
| heal-224 | thumb | 240×160 | 0.0188 | 0.5368 | — | pass |
| heal-224 | JPEG sRGB | 480×320 | 0.0143 | 0.4789 | — | pass |
| heal-224 | TIFF8 sRGB | 480×320 | 0.0143 | 0.4789 | — | pass |
| heal-224 | TIFF16 sRGB | 480×320 | 0.0100 | 0.0687 | — | pass |
| heal-224 | JPEG displayP3 | 480×320 | 0.0174 | 0.5425 | — | pass |
| heal-224 | TIFF8 displayP3 | 480×320 | 0.0174 | 0.5425 | — | pass |
| heal-224 | TIFF16 displayP3 | 480×320 | 0.0116 | 0.0727 | — | pass |
| heal-224 | JPEG adobeRGB1998 | 480×320 | 0.0208 | 0.5579 | — | pass |
| heal-224 | TIFF8 adobeRGB1998 | 480×320 | 0.0208 | 0.5579 | — | pass |
| heal-224 | TIFF16 adobeRGB1998 | 480×320 | 0.0160 | 0.0792 | — | pass |
| chart-uncalibrated | preview | 480×40 | 0.0000 | 0.0000 | 0.3516 | pass |
| chart-uncalibrated | preview thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | detail | 279×21 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | JPEG sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF8 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF16 sRGB | 480×40 | 0.0010 | 0.0251 | — | pass |
| chart-uncalibrated | JPEG displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF8 displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF16 displayP3 | 480×40 | 0.0024 | 0.0275 | — | pass |
| chart-uncalibrated | JPEG adobeRGB1998 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF8 adobeRGB1998 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-uncalibrated | TIFF16 adobeRGB1998 | 480×40 | 0.0086 | 0.0255 | — | pass |
| chart-calibrated-full | preview | 480×40 | 0.0000 | 0.0000 | 0.4004 | pass |
| chart-calibrated-full | preview thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | detail | 279×21 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | JPEG sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | TIFF8 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | TIFF16 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | JPEG displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | TIFF8 displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-full | TIFF16 displayP3 | 480×40 | 0.0011 | 0.0037 | — | pass |
| chart-calibrated-full | JPEG adobeRGB1998 | 480×40 | 0.0208 | 0.4990 | — | pass |
| chart-calibrated-full | TIFF8 adobeRGB1998 | 480×40 | 0.0208 | 0.4990 | — | pass |
| chart-calibrated-full | TIFF16 adobeRGB1998 | 480×40 | 0.0074 | 0.0138 | — | pass |
| chart-calibrated-partial | preview | 480×40 | 0.0000 | 0.0000 | 0.3564 | pass |
| chart-calibrated-partial | preview thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | detail | 279×21 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | JPEG sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF8 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF16 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | JPEG displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF8 displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF16 displayP3 | 480×40 | 0.0012 | 0.0050 | — | pass |
| chart-calibrated-partial | JPEG adobeRGB1998 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF8 adobeRGB1998 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-calibrated-partial | TIFF16 adobeRGB1998 | 480×40 | 0.0073 | 0.0123 | — | pass |
| chart-crosstalk | preview | 480×40 | 0.0000 | 0.0000 | 0.2148 | pass |
| chart-crosstalk | preview thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | detail | 279×21 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | JPEG sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | TIFF8 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | TIFF16 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | JPEG displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | TIFF8 displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-crosstalk | TIFF16 displayP3 | 480×40 | 0.0012 | 0.0045 | — | pass |
| chart-crosstalk | JPEG adobeRGB1998 | 480×40 | 0.0372 | 0.3558 | — | pass |
| chart-crosstalk | TIFF8 adobeRGB1998 | 480×40 | 0.0372 | 0.3558 | — | pass |
| chart-crosstalk | TIFF16 adobeRGB1998 | 480×40 | 0.0076 | 0.0128 | — | pass |
| chart-grade-1.6 | preview | 480×40 | 0.0000 | 0.0000 | 0.3027 | pass |
| chart-grade-1.6 | preview thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | detail | 279×21 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | thumb | 240×20 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | JPEG sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | TIFF8 sRGB | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | TIFF16 sRGB | 480×40 | 0.0015 | 0.0363 | — | pass |
| chart-grade-1.6 | JPEG displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | TIFF8 displayP3 | 480×40 | 0.0000 | 0.0000 | — | pass |
| chart-grade-1.6 | TIFF16 displayP3 | 480×40 | 0.0026 | 0.0388 | — | pass |
| chart-grade-1.6 | JPEG adobeRGB1998 | 480×40 | 0.0783 | 0.6716 | — | pass |
| chart-grade-1.6 | TIFF8 adobeRGB1998 | 480×40 | 0.0783 | 0.6716 | — | pass |
| chart-grade-1.6 | TIFF16 adobeRGB1998 | 480×40 | 0.0108 | 0.0381 | — | pass |
| ektar-density | preview | 900×586 | 0.0309 | 0.5642 | 0.0293 | pass |
| ektar-density | preview thumb | 240×157 | 0.0479 | 0.6702 | — | pass |
| ektar-density | detail | 557×319 | 0.0289 | 0.4971 | — | pass |
| ektar-density | thumb | 240×157 | 0.0357 | 0.5926 | — | pass |
| ektar-density | JPEG sRGB | 960×625 | 0.0227 | 0.4487 | — | pass |
| ektar-density | TIFF8 sRGB | 960×625 | 0.0227 | 0.4487 | — | pass |
| ektar-density | TIFF16 sRGB | 960×625 | 0.0166 | 0.0667 | — | pass |
| ektar-density | JPEG displayP3 | 960×625 | 0.0254 | 0.5056 | — | pass |
| ektar-density | TIFF8 displayP3 | 960×625 | 0.0254 | 0.5056 | — | pass |
| ektar-density | TIFF16 displayP3 | 960×625 | 0.0171 | 0.0689 | — | pass |
| ektar-density | JPEG adobeRGB1998 | 960×625 | 0.0323 | 0.5514 | — | pass |
| ektar-density | TIFF8 adobeRGB1998 | 960×625 | 0.0323 | 0.5514 | — | pass |
| ektar-density | TIFF16 adobeRGB1998 | 960×625 | 0.0208 | 0.0717 | — | pass |
| ektar-legacy | preview | 900×586 | 0.0322 | 0.6234 | 0.0342 | pass |
| ektar-legacy | preview thumb | 240×157 | 0.0560 | 0.8252 | — | pass |
| ektar-legacy | detail | 557×319 | 0.0394 | 0.6475 | — | pass |
| ektar-legacy | thumb | 240×157 | 0.0407 | 0.7110 | — | pass |
| ektar-legacy | JPEG sRGB | 960×625 | 0.0270 | 0.5113 | — | pass |
| ektar-legacy | TIFF8 sRGB | 960×625 | 0.0270 | 0.5113 | — | pass |
| ektar-legacy | TIFF16 sRGB | 960×625 | 0.0199 | 0.1036 | — | pass |
| ektar-legacy | JPEG displayP3 | 960×625 | 0.0290 | 0.5838 | — | pass |
| ektar-legacy | TIFF8 displayP3 | 960×625 | 0.0290 | 0.5838 | — | pass |
| ektar-legacy | TIFF16 displayP3 | 960×625 | 0.0202 | 0.1094 | — | pass |
| ektar-legacy | JPEG adobeRGB1998 | 960×625 | 0.0351 | 0.6232 | — | pass |
| ektar-legacy | TIFF8 adobeRGB1998 | 960×625 | 0.0351 | 0.6232 | — | pass |
| ektar-legacy | TIFF16 adobeRGB1998 | 960×625 | 0.0219 | 0.1125 | — | pass |
| ektar-creative | preview | 900×586 | 0.0536 | 0.7260 | 0.0317 | pass |
| ektar-creative | preview thumb | 240×157 | 0.0659 | 0.8050 | — | pass |
| ektar-creative | detail | 557×319 | 0.0526 | 0.6473 | — | pass |
| ektar-creative | thumb | 240×157 | 0.0639 | 0.9488 | — | pass |
| ektar-creative | JPEG sRGB | 960×625 | 0.0503 | 0.5862 | — | pass |
| ektar-creative | TIFF8 sRGB | 960×625 | 0.0503 | 0.5862 | — | pass |
| ektar-creative | TIFF16 sRGB | 960×625 | 0.0366 | 0.2014 | — | pass |
| ektar-creative | JPEG displayP3 | 960×625 | 0.0566 | 0.8559 | — | pass |
| ektar-creative | TIFF8 displayP3 | 960×625 | 0.0566 | 0.8559 | — | pass |
| ektar-creative | TIFF16 displayP3 | 960×625 | 0.0367 | 0.2007 | — | pass |
| ektar-creative | JPEG adobeRGB1998 | 960×625 | 0.0570 | 0.7200 | — | pass |
| ektar-creative | TIFF8 adobeRGB1998 | 960×625 | 0.0570 | 0.7200 | — | pass |
| ektar-creative | TIFF16 adobeRGB1998 | 960×625 | 0.0390 | 0.2025 | — | pass |
| ektar-heal | preview | 900×586 | 0.2145 | 1.0086 | 0.0562 | pass |
| ektar-heal | preview thumb | 240×157 | 0.1363 | 0.9102 | — | pass |
| ektar-heal | detail | 557×319 | 0.0300 | 0.5073 | — | pass |
| ektar-heal | thumb | 240×157 | 0.1798 | 0.9060 | — | pass |
| ektar-heal | JPEG sRGB | 960×625 | 0.0244 | 0.4561 | — | pass |
| ektar-heal | TIFF8 sRGB | 960×625 | 0.0244 | 0.4561 | — | pass |
| ektar-heal | TIFF16 sRGB | 960×625 | 0.0178 | 0.0775 | — | pass |
| ektar-heal | JPEG displayP3 | 960×625 | 0.0267 | 0.5175 | — | pass |
| ektar-heal | TIFF8 displayP3 | 960×625 | 0.0267 | 0.5175 | — | pass |
| ektar-heal | TIFF16 displayP3 | 960×625 | 0.0183 | 0.0806 | — | pass |
| ektar-heal | JPEG adobeRGB1998 | 960×625 | 0.0326 | 0.5505 | — | pass |
| ektar-heal | TIFF8 adobeRGB1998 | 960×625 | 0.0326 | 0.5505 | — | pass |
| ektar-heal | TIFF16 adobeRGB1998 | 960×625 | 0.0219 | 0.0829 | — | pass |
| colorchecker-density | preview | 600×900 | 0.0008 | 0.0000 | 0.0244 | pass |
| colorchecker-density | preview thumb | 160×240 | 0.0290 | 0.8858 | — | pass |
| colorchecker-density | detail | 557×735 | 0.0008 | 0.0000 | — | pass |
| colorchecker-density | thumb | 160×240 | 0.0242 | 0.8152 | — | pass |
| colorchecker-density | JPEG sRGB | 960×1440 | 0.0000 | 0.0000 | — | pass |
| colorchecker-density | TIFF8 sRGB | 960×1440 | 0.0000 | 0.0000 | — | pass |
| colorchecker-density | TIFF16 sRGB | 960×1440 | 0.0001 | 0.0021 | — | pass |
| colorchecker-density | JPEG displayP3 | 960×1440 | 0.0008 | 0.0000 | — | pass |
| colorchecker-density | TIFF8 displayP3 | 960×1440 | 0.0008 | 0.0000 | — | pass |
| colorchecker-density | TIFF16 displayP3 | 960×1440 | 0.0008 | 0.0057 | — | pass |
| colorchecker-density | JPEG adobeRGB1998 | 960×1440 | 0.0600 | 1.2036 | — | pass |
| colorchecker-density | TIFF8 adobeRGB1998 | 960×1440 | 0.0600 | 1.2036 | — | pass |
| colorchecker-density | TIFF16 adobeRGB1998 | 960×1440 | 0.0098 | 0.0143 | — | pass |
| colorchecker-creative | preview | 600×900 | 0.0857 | 1.1045 | 0.0781 | pass |
| colorchecker-creative | preview thumb | 160×240 | 0.0963 | 1.0248 | — | pass |
| colorchecker-creative | detail | 557×735 | 0.0423 | 0.7245 | — | pass |
| colorchecker-creative | thumb | 160×240 | 0.0943 | 1.1843 | — | pass |
| colorchecker-creative | JPEG sRGB | 960×1440 | 0.0455 | 0.6362 | — | pass |
| colorchecker-creative | TIFF8 sRGB | 960×1440 | 0.0455 | 0.6362 | — | pass |
| colorchecker-creative | TIFF16 sRGB | 960×1440 | 0.0304 | 0.1554 | — | pass |
| colorchecker-creative | JPEG displayP3 | 960×1440 | 0.0446 | 0.7536 | — | pass |
| colorchecker-creative | TIFF8 displayP3 | 960×1440 | 0.0446 | 0.7536 | — | pass |
| colorchecker-creative | TIFF16 displayP3 | 960×1440 | 0.0304 | 0.1551 | — | pass |
| colorchecker-creative | JPEG adobeRGB1998 | 960×1440 | 0.0618 | 0.9028 | — | pass |
| colorchecker-creative | TIFF8 adobeRGB1998 | 960×1440 | 0.0618 | 0.9028 | — | pass |
| colorchecker-creative | TIFF16 adobeRGB1998 | 960×1440 | 0.0324 | 0.1533 | — | pass |
| custom-domain | preview | 480×320 | 0.0282 | 0.5838 | 0.2856 | pass |
| custom-domain | preview thumb | 240×160 | 0.1148 | 0.9005 | — | pass |
| custom-domain | detail | 279×164 | 0.0315 | 0.5962 | — | pass |
| custom-domain | thumb | 240×160 | 0.0224 | 0.5999 | — | pass |
| custom-domain | JPEG sRGB | 480×320 | 0.0280 | 0.5419 | — | pass |
| custom-domain | TIFF8 sRGB | 480×320 | 0.0280 | 0.5419 | — | pass |
| custom-domain | TIFF16 sRGB | 480×320 | 0.0222 | 0.1914 | — | pass |
| custom-domain | JPEG displayP3 | 480×320 | 0.0282 | 0.5838 | — | pass |
| custom-domain | TIFF8 displayP3 | 480×320 | 0.0282 | 0.5838 | — | pass |
| custom-domain | TIFF16 displayP3 | 480×320 | 0.0224 | 0.1925 | — | pass |
| custom-domain | JPEG adobeRGB1998 | 480×320 | 0.0374 | 0.6153 | — | pass |
| custom-domain | TIFF8 adobeRGB1998 | 480×320 | 0.0374 | 0.6153 | — | pass |
| custom-domain | TIFF16 adobeRGB1998 | 480×320 | 0.0269 | 0.1947 | — | pass |
| JNL 自然暖调 | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| JNL 自然暖调 | preview thumb | 240×160 | 0.1234 | 0.8972 | — | pass |
| JNL 自然暖调 | detail | 279×164 | 0.0195 | 0.4332 | — | pass |
| JNL 自然暖调 | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| JNL 自然暖调 | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| JNL 自然暖调 | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| JNL 自然暖调 | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| JNL 自然暖调 | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| JNL 自然暖调 | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| JNL 自然暖调 | TIFF16 displayP3 | 480×320 | 0.0103 | 0.0729 | — | pass |
| JNL 自然暖调 | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| JNL 自然暖调 | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| JNL 自然暖调 | TIFF16 adobeRGB1998 | 480×320 | 0.0145 | 0.0791 | — | pass |
| 清透日光 | preview | 480×320 | 0.0194 | 0.4485 | 0.3223 | pass |
| 清透日光 | preview thumb | 240×160 | 0.1154 | 0.8130 | — | pass |
| 清透日光 | detail | 279×164 | 0.0332 | 0.5214 | — | pass |
| 清透日光 | thumb | 240×160 | 0.0220 | 0.5210 | — | pass |
| 清透日光 | JPEG sRGB | 480×320 | 0.0137 | 0.3905 | — | pass |
| 清透日光 | TIFF8 sRGB | 480×320 | 0.0137 | 0.3905 | — | pass |
| 清透日光 | TIFF16 sRGB | 480×320 | 0.0108 | 0.0594 | — | pass |
| 清透日光 | JPEG displayP3 | 480×320 | 0.0194 | 0.4485 | — | pass |
| 清透日光 | TIFF8 displayP3 | 480×320 | 0.0194 | 0.4485 | — | pass |
| 清透日光 | TIFF16 displayP3 | 480×320 | 0.0135 | 0.0655 | — | pass |
| 清透日光 | JPEG adobeRGB1998 | 480×320 | 0.0161 | 0.4320 | — | pass |
| 清透日光 | TIFF8 adobeRGB1998 | 480×320 | 0.0161 | 0.4320 | — | pass |
| 清透日光 | TIFF16 adobeRGB1998 | 480×320 | 0.0142 | 0.0623 | — | pass |
| 柔和人像 | preview | 480×320 | 0.0489 | 0.7805 | 0.1978 | pass |
| 柔和人像 | preview thumb | 240×160 | 0.1562 | 0.9949 | — | pass |
| 柔和人像 | detail | 279×164 | 0.0339 | 0.6606 | — | pass |
| 柔和人像 | thumb | 240×160 | 0.0503 | 0.7665 | — | pass |
| 柔和人像 | JPEG sRGB | 480×320 | 0.0418 | 0.6508 | — | pass |
| 柔和人像 | TIFF8 sRGB | 480×320 | 0.0418 | 0.6508 | — | pass |
| 柔和人像 | TIFF16 sRGB | 480×320 | 0.0247 | 0.2105 | — | pass |
| 柔和人像 | JPEG displayP3 | 480×320 | 0.0489 | 0.7805 | — | pass |
| 柔和人像 | TIFF8 displayP3 | 480×320 | 0.0489 | 0.7805 | — | pass |
| 柔和人像 | TIFF16 displayP3 | 480×320 | 0.0253 | 0.2108 | — | pass |
| 柔和人像 | JPEG adobeRGB1998 | 480×320 | 0.0987 | 1.1771 | — | pass |
| 柔和人像 | TIFF8 adobeRGB1998 | 480×320 | 0.0987 | 1.1771 | — | pass |
| 柔和人像 | TIFF16 adobeRGB1998 | 480×320 | 0.0272 | 0.2071 | — | pass |
| 高对比街拍 | preview | 480×320 | 0.0122 | 0.4089 | 0.3296 | pass |
| 高对比街拍 | preview thumb | 240×160 | 0.1129 | 0.8138 | — | pass |
| 高对比街拍 | detail | 279×164 | 0.0157 | 0.4033 | — | pass |
| 高对比街拍 | thumb | 240×160 | 0.0120 | 0.3923 | — | pass |
| 高对比街拍 | JPEG sRGB | 480×320 | 0.0095 | 0.3514 | — | pass |
| 高对比街拍 | TIFF8 sRGB | 480×320 | 0.0095 | 0.3514 | — | pass |
| 高对比街拍 | TIFF16 sRGB | 480×320 | 0.0070 | 0.0551 | — | pass |
| 高对比街拍 | JPEG displayP3 | 480×320 | 0.0122 | 0.4089 | — | pass |
| 高对比街拍 | TIFF8 displayP3 | 480×320 | 0.0122 | 0.4089 | — | pass |
| 高对比街拍 | TIFF16 displayP3 | 480×320 | 0.0081 | 0.0566 | — | pass |
| 高对比街拍 | JPEG adobeRGB1998 | 480×320 | 0.0176 | 0.5161 | — | pass |
| 高对比街拍 | TIFF8 adobeRGB1998 | 480×320 | 0.0176 | 0.5161 | — | pass |
| 高对比街拍 | TIFF16 adobeRGB1998 | 480×320 | 0.0128 | 0.0577 | — | pass |
| 中性扫描 | preview | 480×320 | 0.0012 | 0.0000 | 0.1831 | pass |
| 中性扫描 | preview thumb | 240×160 | 0.1139 | 0.9009 | — | pass |
| 中性扫描 | detail | 279×164 | 0.0019 | 0.0000 | — | pass |
| 中性扫描 | thumb | 240×160 | 0.0011 | 0.0000 | — | pass |
| 中性扫描 | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| 中性扫描 | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| 中性扫描 | TIFF16 sRGB | 480×320 | 0.0000 | 0.0007 | — | pass |
| 中性扫描 | JPEG displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| 中性扫描 | TIFF8 displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| 中性扫描 | TIFF16 displayP3 | 480×320 | 0.0012 | 0.0052 | — | pass |
| 中性扫描 | JPEG adobeRGB1998 | 480×320 | 0.0136 | 0.4439 | — | pass |
| 中性扫描 | TIFF8 adobeRGB1998 | 480×320 | 0.0136 | 0.4439 | — | pass |
| 中性扫描 | TIFF16 adobeRGB1998 | 480×320 | 0.0080 | 0.0158 | — | pass |
| kodak-gold-200 | preview | 480×320 | 0.0217 | 0.5964 | 0.2588 | pass |
| kodak-gold-200 | preview thumb | 240×160 | 0.1389 | 0.9560 | — | pass |
| kodak-gold-200 | detail | 279×164 | 0.0222 | 0.4374 | — | pass |
| kodak-gold-200 | thumb | 240×160 | 0.0219 | 0.6357 | — | pass |
| kodak-gold-200 | JPEG sRGB | 480×320 | 0.0151 | 0.4679 | — | pass |
| kodak-gold-200 | TIFF8 sRGB | 480×320 | 0.0151 | 0.4679 | — | pass |
| kodak-gold-200 | TIFF16 sRGB | 480×320 | 0.0107 | 0.0740 | — | pass |
| kodak-gold-200 | JPEG displayP3 | 480×320 | 0.0217 | 0.5964 | — | pass |
| kodak-gold-200 | TIFF8 displayP3 | 480×320 | 0.0217 | 0.5964 | — | pass |
| kodak-gold-200 | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0746 | — | pass |
| kodak-gold-200 | JPEG adobeRGB1998 | 480×320 | 0.0205 | 0.5920 | — | pass |
| kodak-gold-200 | TIFF8 adobeRGB1998 | 480×320 | 0.0205 | 0.5920 | — | pass |
| kodak-gold-200 | TIFF16 adobeRGB1998 | 480×320 | 0.0136 | 0.0727 | — | pass |
| kodak-portra-160 | preview | 480×320 | 0.0273 | 0.6353 | 0.3613 | pass |
| kodak-portra-160 | preview thumb | 240×160 | 0.1539 | 0.9644 | — | pass |
| kodak-portra-160 | detail | 279×164 | 0.0287 | 0.4965 | — | pass |
| kodak-portra-160 | thumb | 240×160 | 0.0269 | 0.6350 | — | pass |
| kodak-portra-160 | JPEG sRGB | 480×320 | 0.0251 | 0.5730 | — | pass |
| kodak-portra-160 | TIFF8 sRGB | 480×320 | 0.0251 | 0.5730 | — | pass |
| kodak-portra-160 | TIFF16 sRGB | 480×320 | 0.0169 | 0.1486 | — | pass |
| kodak-portra-160 | JPEG displayP3 | 480×320 | 0.0273 | 0.6353 | — | pass |
| kodak-portra-160 | TIFF8 displayP3 | 480×320 | 0.0273 | 0.6353 | — | pass |
| kodak-portra-160 | TIFF16 displayP3 | 480×320 | 0.0170 | 0.1494 | — | pass |
| kodak-portra-160 | JPEG adobeRGB1998 | 480×320 | 0.0310 | 0.6791 | — | pass |
| kodak-portra-160 | TIFF8 adobeRGB1998 | 480×320 | 0.0310 | 0.6791 | — | pass |
| kodak-portra-160 | TIFF16 adobeRGB1998 | 480×320 | 0.0205 | 0.1481 | — | pass |
| kodak-portra-400 | preview | 480×320 | 0.0204 | 0.5842 | 0.2271 | pass |
| kodak-portra-400 | preview thumb | 240×160 | 0.1488 | 0.9594 | — | pass |
| kodak-portra-400 | detail | 279×164 | 0.0227 | 0.4894 | — | pass |
| kodak-portra-400 | thumb | 240×160 | 0.0214 | 0.5764 | — | pass |
| kodak-portra-400 | JPEG sRGB | 480×320 | 0.0187 | 0.4940 | — | pass |
| kodak-portra-400 | TIFF8 sRGB | 480×320 | 0.0187 | 0.4940 | — | pass |
| kodak-portra-400 | TIFF16 sRGB | 480×320 | 0.0118 | 0.0693 | — | pass |
| kodak-portra-400 | JPEG displayP3 | 480×320 | 0.0204 | 0.5842 | — | pass |
| kodak-portra-400 | TIFF8 displayP3 | 480×320 | 0.0204 | 0.5842 | — | pass |
| kodak-portra-400 | TIFF16 displayP3 | 480×320 | 0.0120 | 0.0697 | — | pass |
| kodak-portra-400 | JPEG adobeRGB1998 | 480×320 | 0.0215 | 0.5801 | — | pass |
| kodak-portra-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0215 | 0.5801 | — | pass |
| kodak-portra-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0151 | 0.0713 | — | pass |
| kodak-colorplus-200 | preview | 480×320 | 0.0173 | 0.5546 | 0.2612 | pass |
| kodak-colorplus-200 | preview thumb | 240×160 | 0.1371 | 0.9625 | — | pass |
| kodak-colorplus-200 | detail | 279×164 | 0.0206 | 0.4499 | — | pass |
| kodak-colorplus-200 | thumb | 240×160 | 0.0184 | 0.5655 | — | pass |
| kodak-colorplus-200 | JPEG sRGB | 480×320 | 0.0146 | 0.5000 | — | pass |
| kodak-colorplus-200 | TIFF8 sRGB | 480×320 | 0.0146 | 0.5000 | — | pass |
| kodak-colorplus-200 | TIFF16 sRGB | 480×320 | 0.0098 | 0.0604 | — | pass |
| kodak-colorplus-200 | JPEG displayP3 | 480×320 | 0.0173 | 0.5546 | — | pass |
| kodak-colorplus-200 | TIFF8 displayP3 | 480×320 | 0.0173 | 0.5546 | — | pass |
| kodak-colorplus-200 | TIFF16 displayP3 | 480×320 | 0.0100 | 0.0600 | — | pass |
| kodak-colorplus-200 | JPEG adobeRGB1998 | 480×320 | 0.0169 | 0.5146 | — | pass |
| kodak-colorplus-200 | TIFF8 adobeRGB1998 | 480×320 | 0.0169 | 0.5146 | — | pass |
| kodak-colorplus-200 | TIFF16 adobeRGB1998 | 480×320 | 0.0126 | 0.0603 | — | pass |
| kodak-ultramax-400 | preview | 480×320 | 0.0200 | 0.5989 | 0.2856 | pass |
| kodak-ultramax-400 | preview thumb | 240×160 | 0.1330 | 0.9635 | — | pass |
| kodak-ultramax-400 | detail | 279×164 | 0.0207 | 0.4691 | — | pass |
| kodak-ultramax-400 | thumb | 240×160 | 0.0220 | 0.6315 | — | pass |
| kodak-ultramax-400 | JPEG sRGB | 480×320 | 0.0165 | 0.5165 | — | pass |
| kodak-ultramax-400 | TIFF8 sRGB | 480×320 | 0.0165 | 0.5165 | — | pass |
| kodak-ultramax-400 | TIFF16 sRGB | 480×320 | 0.0102 | 0.0753 | — | pass |
| kodak-ultramax-400 | JPEG displayP3 | 480×320 | 0.0200 | 0.5989 | — | pass |
| kodak-ultramax-400 | TIFF8 displayP3 | 480×320 | 0.0200 | 0.5989 | — | pass |
| kodak-ultramax-400 | TIFF16 displayP3 | 480×320 | 0.0105 | 0.0753 | — | pass |
| kodak-ultramax-400 | JPEG adobeRGB1998 | 480×320 | 0.0159 | 0.4855 | — | pass |
| kodak-ultramax-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0159 | 0.4855 | — | pass |
| kodak-ultramax-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0130 | 0.0721 | — | pass |
| fujicolor-c200 | preview | 480×320 | 0.0199 | 0.6109 | 0.2539 | pass |
| fujicolor-c200 | preview thumb | 240×160 | 0.1412 | 1.0274 | — | pass |
| fujicolor-c200 | detail | 279×164 | 0.0213 | 0.4605 | — | pass |
| fujicolor-c200 | thumb | 240×160 | 0.0190 | 0.6015 | — | pass |
| fujicolor-c200 | JPEG sRGB | 480×320 | 0.0197 | 0.5563 | — | pass |
| fujicolor-c200 | TIFF8 sRGB | 480×320 | 0.0197 | 0.5563 | — | pass |
| fujicolor-c200 | TIFF16 sRGB | 480×320 | 0.0106 | 0.0637 | — | pass |
| fujicolor-c200 | JPEG displayP3 | 480×320 | 0.0199 | 0.6109 | — | pass |
| fujicolor-c200 | TIFF8 displayP3 | 480×320 | 0.0199 | 0.6109 | — | pass |
| fujicolor-c200 | TIFF16 displayP3 | 480×320 | 0.0108 | 0.0643 | — | pass |
| fujicolor-c200 | JPEG adobeRGB1998 | 480×320 | 0.0191 | 0.5432 | — | pass |
| fujicolor-c200 | TIFF8 adobeRGB1998 | 480×320 | 0.0191 | 0.5432 | — | pass |
| fujicolor-c200 | TIFF16 adobeRGB1998 | 480×320 | 0.0136 | 0.0614 | — | pass |
| fujifilm-superia-400 | preview | 480×320 | 0.0197 | 0.6228 | 0.2466 | pass |
| fujifilm-superia-400 | preview thumb | 240×160 | 0.1353 | 0.9902 | — | pass |
| fujifilm-superia-400 | detail | 279×164 | 0.0214 | 0.4733 | — | pass |
| fujifilm-superia-400 | thumb | 240×160 | 0.0177 | 0.5767 | — | pass |
| fujifilm-superia-400 | JPEG sRGB | 480×320 | 0.0159 | 0.5242 | — | pass |
| fujifilm-superia-400 | TIFF8 sRGB | 480×320 | 0.0159 | 0.5242 | — | pass |
| fujifilm-superia-400 | TIFF16 sRGB | 480×320 | 0.0098 | 0.0691 | — | pass |
| fujifilm-superia-400 | JPEG displayP3 | 480×320 | 0.0197 | 0.6228 | — | pass |
| fujifilm-superia-400 | TIFF8 displayP3 | 480×320 | 0.0197 | 0.6228 | — | pass |
| fujifilm-superia-400 | TIFF16 displayP3 | 480×320 | 0.0101 | 0.0694 | — | pass |
| fujifilm-superia-400 | JPEG adobeRGB1998 | 480×320 | 0.0174 | 0.5133 | — | pass |
| fujifilm-superia-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0174 | 0.5133 | — | pass |
| fujifilm-superia-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0125 | 0.0660 | — | pass |
| cinestill-800t | preview | 480×320 | 0.0211 | 0.5286 | 0.2612 | pass |
| cinestill-800t | preview thumb | 240×160 | 0.1446 | 0.9792 | — | pass |
| cinestill-800t | detail | 279×164 | 0.0329 | 0.5202 | — | pass |
| cinestill-800t | thumb | 240×160 | 0.0214 | 0.5568 | — | pass |
| cinestill-800t | JPEG sRGB | 480×320 | 0.0186 | 0.4943 | — | pass |
| cinestill-800t | TIFF8 sRGB | 480×320 | 0.0186 | 0.4943 | — | pass |
| cinestill-800t | TIFF16 sRGB | 480×320 | 0.0111 | 0.0703 | — | pass |
| cinestill-800t | JPEG displayP3 | 480×320 | 0.0211 | 0.5286 | — | pass |
| cinestill-800t | TIFF8 displayP3 | 480×320 | 0.0211 | 0.5286 | — | pass |
| cinestill-800t | TIFF16 displayP3 | 480×320 | 0.0113 | 0.0705 | — | pass |
| cinestill-800t | JPEG adobeRGB1998 | 480×320 | 0.0197 | 0.4892 | — | pass |
| cinestill-800t | TIFF8 adobeRGB1998 | 480×320 | 0.0197 | 0.4892 | — | pass |
| cinestill-800t | TIFF16 adobeRGB1998 | 480×320 | 0.0143 | 0.0705 | — | pass |
| ilford-hp5-plus | preview | 480×320 | 0.0083 | 0.3292 | 0.0732 | pass |
| ilford-hp5-plus | preview thumb | 240×160 | 0.0436 | 0.3974 | — | pass |
| ilford-hp5-plus | detail | 279×164 | 0.0119 | 0.3453 | — | pass |
| ilford-hp5-plus | thumb | 240×160 | 0.0084 | 0.3308 | — | pass |
| ilford-hp5-plus | JPEG sRGB | 480×320 | 0.0083 | 0.3292 | — | pass |
| ilford-hp5-plus | TIFF8 sRGB | 480×320 | 0.0083 | 0.3292 | — | pass |
| ilford-hp5-plus | TIFF16 sRGB | 480×320 | 0.0080 | 0.0463 | — | pass |
| ilford-hp5-plus | JPEG displayP3 | 480×320 | 0.0083 | 0.3292 | — | pass |
| ilford-hp5-plus | TIFF8 displayP3 | 480×320 | 0.0083 | 0.3292 | — | pass |
| ilford-hp5-plus | TIFF16 displayP3 | 480×320 | 0.0082 | 0.0463 | — | pass |
| ilford-hp5-plus | JPEG adobeRGB1998 | 480×320 | 0.0074 | 0.3465 | — | pass |
| ilford-hp5-plus | TIFF8 adobeRGB1998 | 480×320 | 0.0074 | 0.3465 | — | pass |
| ilford-hp5-plus | TIFF16 adobeRGB1998 | 480×320 | 0.0100 | 0.0404 | — | pass |
| kodak-tri-x-400 | preview | 480×320 | 0.0081 | 0.3286 | 0.0952 | pass |
| kodak-tri-x-400 | preview thumb | 240×160 | 0.0493 | 0.3974 | — | pass |
| kodak-tri-x-400 | detail | 279×164 | 0.0111 | 0.3476 | — | pass |
| kodak-tri-x-400 | thumb | 240×160 | 0.0076 | 0.3300 | — | pass |
| kodak-tri-x-400 | JPEG sRGB | 480×320 | 0.0081 | 0.3286 | — | pass |
| kodak-tri-x-400 | TIFF8 sRGB | 480×320 | 0.0081 | 0.3286 | — | pass |
| kodak-tri-x-400 | TIFF16 sRGB | 480×320 | 0.0077 | 0.0590 | — | pass |
| kodak-tri-x-400 | JPEG displayP3 | 480×320 | 0.0081 | 0.3286 | — | pass |
| kodak-tri-x-400 | TIFF8 displayP3 | 480×320 | 0.0081 | 0.3286 | — | pass |
| kodak-tri-x-400 | TIFF16 displayP3 | 480×320 | 0.0079 | 0.0590 | — | pass |
| kodak-tri-x-400 | JPEG adobeRGB1998 | 480×320 | 0.0069 | 0.3440 | — | pass |
| kodak-tri-x-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0069 | 0.3440 | — | pass |
| kodak-tri-x-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0099 | 0.0527 | — | pass |
| generic-color-negative | preview | 480×320 | 0.0161 | 0.4427 | 0.2734 | pass |
| generic-color-negative | preview thumb | 240×160 | 0.1115 | 0.7407 | — | pass |
| generic-color-negative | detail | 279×164 | 0.0215 | 0.4381 | — | pass |
| generic-color-negative | thumb | 240×160 | 0.0175 | 0.4614 | — | pass |
| generic-color-negative | JPEG sRGB | 480×320 | 0.0136 | 0.4113 | — | pass |
| generic-color-negative | TIFF8 sRGB | 480×320 | 0.0136 | 0.4113 | — | pass |
| generic-color-negative | TIFF16 sRGB | 480×320 | 0.0104 | 0.0648 | — | pass |
| generic-color-negative | JPEG displayP3 | 480×320 | 0.0161 | 0.4427 | — | pass |
| generic-color-negative | TIFF8 displayP3 | 480×320 | 0.0161 | 0.4427 | — | pass |
| generic-color-negative | TIFF16 displayP3 | 480×320 | 0.0115 | 0.0713 | — | pass |
| generic-color-negative | JPEG adobeRGB1998 | 480×320 | 0.0168 | 0.4872 | — | pass |
| generic-color-negative | TIFF8 adobeRGB1998 | 480×320 | 0.0168 | 0.4872 | — | pass |
| generic-color-negative | TIFF16 adobeRGB1998 | 480×320 | 0.0139 | 0.0678 | — | pass |
| generic-bw-negative | preview | 480×320 | 0.0082 | 0.3286 | 0.1074 | pass |
| generic-bw-negative | preview thumb | 240×160 | 0.0404 | 0.3960 | — | pass |
| generic-bw-negative | detail | 279×164 | 0.0119 | 0.3466 | — | pass |
| generic-bw-negative | thumb | 240×160 | 0.0078 | 0.3265 | — | pass |
| generic-bw-negative | JPEG sRGB | 480×320 | 0.0082 | 0.3286 | — | pass |
| generic-bw-negative | TIFF8 sRGB | 480×320 | 0.0082 | 0.3286 | — | pass |
| generic-bw-negative | TIFF16 sRGB | 480×320 | 0.0080 | 0.0469 | — | pass |
| generic-bw-negative | JPEG displayP3 | 480×320 | 0.0082 | 0.3286 | — | pass |
| generic-bw-negative | TIFF8 displayP3 | 480×320 | 0.0082 | 0.3286 | — | pass |
| generic-bw-negative | TIFF16 displayP3 | 480×320 | 0.0081 | 0.0469 | — | pass |
| generic-bw-negative | JPEG adobeRGB1998 | 480×320 | 0.0079 | 0.3544 | — | pass |
| generic-bw-negative | TIFF8 adobeRGB1998 | 480×320 | 0.0079 | 0.3544 | — | pass |
| generic-bw-negative | TIFF16 adobeRGB1998 | 480×320 | 0.0102 | 0.0425 | — | pass |
| legacy-tone | preview | 480×320 | 0.0066 | 0.2966 | 0.2148 | pass |
| legacy-tone | preview thumb | 240×160 | 0.1196 | 0.8249 | — | pass |
| legacy-tone | detail | 279×164 | 0.0048 | 0.1839 | — | pass |
| legacy-tone | thumb | 240×160 | 0.0062 | 0.2813 | — | pass |
| legacy-tone | JPEG sRGB | 480×320 | 0.0048 | 0.2064 | — | pass |
| legacy-tone | TIFF8 sRGB | 480×320 | 0.0048 | 0.2064 | — | pass |
| legacy-tone | TIFF16 sRGB | 480×320 | 0.0035 | 0.0350 | — | pass |
| legacy-tone | JPEG displayP3 | 480×320 | 0.0066 | 0.2966 | — | pass |
| legacy-tone | TIFF8 displayP3 | 480×320 | 0.0066 | 0.2966 | — | pass |
| legacy-tone | TIFF16 displayP3 | 480×320 | 0.0041 | 0.0424 | — | pass |
| legacy-tone | JPEG adobeRGB1998 | 480×320 | 0.0150 | 0.4625 | — | pass |
| legacy-tone | TIFF8 adobeRGB1998 | 480×320 | 0.0150 | 0.4625 | — | pass |
| legacy-tone | TIFF16 adobeRGB1998 | 480×320 | 0.0094 | 0.0494 | — | pass |
| levels-lift | preview | 480×320 | 0.0187 | 0.5762 | 0.1880 | pass |
| levels-lift | preview thumb | 240×160 | 0.1234 | 0.9281 | — | pass |
| levels-lift | detail | 279×164 | 0.0269 | 0.5032 | — | pass |
| levels-lift | thumb | 240×160 | 0.0197 | 0.6078 | — | pass |
| levels-lift | JPEG sRGB | 480×320 | 0.0147 | 0.4777 | — | pass |
| levels-lift | TIFF8 sRGB | 480×320 | 0.0147 | 0.4777 | — | pass |
| levels-lift | TIFF16 sRGB | 480×320 | 0.0103 | 0.0673 | — | pass |
| levels-lift | JPEG displayP3 | 480×320 | 0.0187 | 0.5762 | — | pass |
| levels-lift | TIFF8 displayP3 | 480×320 | 0.0187 | 0.5762 | — | pass |
| levels-lift | TIFF16 displayP3 | 480×320 | 0.0115 | 0.0725 | — | pass |
| levels-lift | JPEG adobeRGB1998 | 480×320 | 0.0213 | 0.6145 | — | pass |
| levels-lift | TIFF8 adobeRGB1998 | 480×320 | 0.0213 | 0.6145 | — | pass |
| levels-lift | TIFF16 adobeRGB1998 | 480×320 | 0.0147 | 0.0779 | — | pass |
| mono-none | preview | 480×320 | 0.0047 | 0.2586 | 0.0879 | pass |
| mono-none | preview thumb | 240×160 | 0.0402 | 0.3960 | — | pass |
| mono-none | detail | 279×164 | 0.0072 | 0.2853 | — | pass |
| mono-none | thumb | 240×160 | 0.0055 | 0.2837 | — | pass |
| mono-none | JPEG sRGB | 480×320 | 0.0047 | 0.2586 | — | pass |
| mono-none | TIFF8 sRGB | 480×320 | 0.0047 | 0.2586 | — | pass |
| mono-none | TIFF16 sRGB | 480×320 | 0.0052 | 0.0304 | — | pass |
| mono-none | JPEG displayP3 | 480×320 | 0.0047 | 0.2586 | — | pass |
| mono-none | TIFF8 displayP3 | 480×320 | 0.0047 | 0.2586 | — | pass |
| mono-none | TIFF16 displayP3 | 480×320 | 0.0053 | 0.0304 | — | pass |
| mono-none | JPEG adobeRGB1998 | 480×320 | 0.0059 | 0.2966 | — | pass |
| mono-none | TIFF8 adobeRGB1998 | 480×320 | 0.0059 | 0.2966 | — | pass |
| mono-none | TIFF16 adobeRGB1998 | 480×320 | 0.0086 | 0.0379 | — | pass |
| mono-yellow | preview | 480×320 | 0.0047 | 0.2525 | 0.1855 | pass |
| mono-yellow | preview thumb | 240×160 | 0.0450 | 0.3957 | — | pass |
| mono-yellow | detail | 279×164 | 0.0070 | 0.2665 | — | pass |
| mono-yellow | thumb | 240×160 | 0.0047 | 0.2625 | — | pass |
| mono-yellow | JPEG sRGB | 480×320 | 0.0047 | 0.2525 | — | pass |
| mono-yellow | TIFF8 sRGB | 480×320 | 0.0047 | 0.2525 | — | pass |
| mono-yellow | TIFF16 sRGB | 480×320 | 0.0054 | 0.0306 | — | pass |
| mono-yellow | JPEG displayP3 | 480×320 | 0.0047 | 0.2525 | — | pass |
| mono-yellow | TIFF8 displayP3 | 480×320 | 0.0047 | 0.2525 | — | pass |
| mono-yellow | TIFF16 displayP3 | 480×320 | 0.0055 | 0.0306 | — | pass |
| mono-yellow | JPEG adobeRGB1998 | 480×320 | 0.0056 | 0.2843 | — | pass |
| mono-yellow | TIFF8 adobeRGB1998 | 480×320 | 0.0056 | 0.2843 | — | pass |
| mono-yellow | TIFF16 adobeRGB1998 | 480×320 | 0.0090 | 0.0385 | — | pass |
| mono-orange | preview | 480×320 | 0.0058 | 0.2748 | 0.0928 | pass |
| mono-orange | preview thumb | 240×160 | 0.0468 | 0.3974 | — | pass |
| mono-orange | detail | 279×164 | 0.0080 | 0.3141 | — | pass |
| mono-orange | thumb | 240×160 | 0.0059 | 0.2837 | — | pass |
| mono-orange | JPEG sRGB | 480×320 | 0.0058 | 0.2748 | — | pass |
| mono-orange | TIFF8 sRGB | 480×320 | 0.0058 | 0.2748 | — | pass |
| mono-orange | TIFF16 sRGB | 480×320 | 0.0056 | 0.0317 | — | pass |
| mono-orange | JPEG displayP3 | 480×320 | 0.0058 | 0.2748 | — | pass |
| mono-orange | TIFF8 displayP3 | 480×320 | 0.0058 | 0.2748 | — | pass |
| mono-orange | TIFF16 displayP3 | 480×320 | 0.0058 | 0.0317 | — | pass |
| mono-orange | JPEG adobeRGB1998 | 480×320 | 0.0065 | 0.3041 | — | pass |
| mono-orange | TIFF8 adobeRGB1998 | 480×320 | 0.0065 | 0.3041 | — | pass |
| mono-orange | TIFF16 adobeRGB1998 | 480×320 | 0.0091 | 0.0390 | — | pass |
| mono-red | preview | 480×320 | 0.0041 | 0.2325 | 0.4712 | pass |
| mono-red | preview thumb | 240×160 | 0.0456 | 0.3960 | — | pass |
| mono-red | detail | 279×164 | 0.0065 | 0.2933 | — | pass |
| mono-red | thumb | 240×160 | 0.0042 | 0.2432 | — | pass |
| mono-red | JPEG sRGB | 480×320 | 0.0041 | 0.2325 | — | pass |
| mono-red | TIFF8 sRGB | 480×320 | 0.0041 | 0.2325 | — | pass |
| mono-red | TIFF16 sRGB | 480×320 | 0.0043 | 0.0326 | — | pass |
| mono-red | JPEG displayP3 | 480×320 | 0.0041 | 0.2325 | — | pass |
| mono-red | TIFF8 displayP3 | 480×320 | 0.0041 | 0.2325 | — | pass |
| mono-red | TIFF16 displayP3 | 480×320 | 0.0045 | 0.0326 | — | pass |
| mono-red | JPEG adobeRGB1998 | 480×320 | 0.0055 | 0.2762 | — | pass |
| mono-red | TIFF8 adobeRGB1998 | 480×320 | 0.0055 | 0.2762 | — | pass |
| mono-red | TIFF16 adobeRGB1998 | 480×320 | 0.0079 | 0.0414 | — | pass |
| mono-green | preview | 480×320 | 0.0046 | 0.2638 | 0.1001 | pass |
| mono-green | preview thumb | 240×160 | 0.0422 | 0.3968 | — | pass |
| mono-green | detail | 279×164 | 0.0061 | 0.2933 | — | pass |
| mono-green | thumb | 240×160 | 0.0049 | 0.2748 | — | pass |
| mono-green | JPEG sRGB | 480×320 | 0.0046 | 0.2638 | — | pass |
| mono-green | TIFF8 sRGB | 480×320 | 0.0046 | 0.2638 | — | pass |
| mono-green | TIFF16 sRGB | 480×320 | 0.0044 | 0.0306 | — | pass |
| mono-green | JPEG displayP3 | 480×320 | 0.0046 | 0.2638 | — | pass |
| mono-green | TIFF8 displayP3 | 480×320 | 0.0046 | 0.2638 | — | pass |
| mono-green | TIFF16 displayP3 | 480×320 | 0.0046 | 0.0306 | — | pass |
| mono-green | JPEG adobeRGB1998 | 480×320 | 0.0055 | 0.3041 | — | pass |
| mono-green | TIFF8 adobeRGB1998 | 480×320 | 0.0055 | 0.3041 | — | pass |
| mono-green | TIFF16 adobeRGB1998 | 480×320 | 0.0081 | 0.0391 | — | pass |
| tone-none | preview | 480×320 | 0.0391 | 0.9459 | 0.2539 | pass |
| tone-none | preview thumb | 240×160 | 0.2075 | 1.1693 | — | pass |
| tone-none | detail | 279×164 | 0.0604 | 0.9637 | — | pass |
| tone-none | thumb | 240×160 | 0.0414 | 0.9519 | — | pass |
| tone-none | JPEG sRGB | 480×320 | 0.0336 | 0.7960 | — | pass |
| tone-none | TIFF8 sRGB | 480×320 | 0.0336 | 0.7960 | — | pass |
| tone-none | TIFF16 sRGB | 480×320 | 0.0071 | 0.0471 | — | pass |
| tone-none | JPEG displayP3 | 480×320 | 0.0391 | 0.9459 | — | pass |
| tone-none | TIFF8 displayP3 | 480×320 | 0.0391 | 0.9459 | — | pass |
| tone-none | TIFF16 displayP3 | 480×320 | 0.0074 | 0.0532 | — | pass |
| tone-none | JPEG adobeRGB1998 | 480×320 | 0.0463 | 1.0365 | — | pass |
| tone-none | TIFF8 adobeRGB1998 | 480×320 | 0.0463 | 1.0365 | — | pass |
| tone-none | TIFF16 adobeRGB1998 | 480×320 | 0.0108 | 0.0533 | — | pass |
| tone-selenium | preview | 450×300 | 0.0409 | 0.8940 | 0.0366 | pass |
| tone-selenium | preview thumb | 240×160 | 0.0584 | 0.9141 | — | pass |
| tone-selenium | detail | 262×153 | 0.0595 | 0.9133 | — | pass |
| tone-selenium | thumb | 240×160 | 0.0405 | 0.8784 | — | pass |
| tone-selenium | JPEG sRGB | 450×300 | 0.0341 | 0.7531 | — | pass |
| tone-selenium | TIFF8 sRGB | 450×300 | 0.0341 | 0.7531 | — | pass |
| tone-selenium | TIFF16 sRGB | 450×300 | 0.0087 | 0.0555 | — | pass |
| tone-selenium | JPEG displayP3 | 450×300 | 0.0409 | 0.8940 | — | pass |
| tone-selenium | TIFF8 displayP3 | 450×300 | 0.0409 | 0.8940 | — | pass |
| tone-selenium | TIFF16 displayP3 | 450×300 | 0.0089 | 0.0607 | — | pass |
| tone-selenium | JPEG adobeRGB1998 | 450×300 | 0.0442 | 0.8823 | — | pass |
| tone-selenium | TIFF8 adobeRGB1998 | 450×300 | 0.0442 | 0.8823 | — | pass |
| tone-selenium | TIFF16 adobeRGB1998 | 450×300 | 0.0118 | 0.0629 | — | pass |
| tone-sepia | preview | 407×258 | 0.0443 | 0.7934 | 0.1001 | pass |
| tone-sepia | preview thumb | 240×153 | 0.0663 | 0.8437 | — | pass |
| tone-sepia | detail | 237×132 | 0.0515 | 0.7988 | — | pass |
| tone-sepia | thumb | 240×153 | 0.0443 | 0.7936 | — | pass |
| tone-sepia | JPEG sRGB | 407×258 | 0.0378 | 0.6673 | — | pass |
| tone-sepia | TIFF8 sRGB | 407×258 | 0.0378 | 0.6673 | — | pass |
| tone-sepia | TIFF16 sRGB | 407×258 | 0.0116 | 0.0584 | — | pass |
| tone-sepia | JPEG displayP3 | 407×258 | 0.0443 | 0.7934 | — | pass |
| tone-sepia | TIFF8 displayP3 | 407×258 | 0.0443 | 0.7934 | — | pass |
| tone-sepia | TIFF16 displayP3 | 407×258 | 0.0119 | 0.0632 | — | pass |
| tone-sepia | JPEG adobeRGB1998 | 407×258 | 0.0482 | 0.8328 | — | pass |
| tone-sepia | TIFF8 adobeRGB1998 | 407×258 | 0.0482 | 0.8328 | — | pass |
| tone-sepia | TIFF16 adobeRGB1998 | 407×258 | 0.0131 | 0.0649 | — | pass |
| tone-cold | preview | 480×320 | 0.0335 | 0.8254 | 0.1855 | pass |
| tone-cold | preview thumb | 240×160 | 0.1826 | 1.1065 | — | pass |
| tone-cold | detail | 279×164 | 0.0545 | 0.8531 | — | pass |
| tone-cold | thumb | 240×160 | 0.0317 | 0.8353 | — | pass |
| tone-cold | JPEG sRGB | 480×320 | 0.0284 | 0.7060 | — | pass |
| tone-cold | TIFF8 sRGB | 480×320 | 0.0284 | 0.7060 | — | pass |
| tone-cold | TIFF16 sRGB | 480×320 | 0.0073 | 0.0545 | — | pass |
| tone-cold | JPEG displayP3 | 480×320 | 0.0335 | 0.8254 | — | pass |
| tone-cold | TIFF8 displayP3 | 480×320 | 0.0335 | 0.8254 | — | pass |
| tone-cold | TIFF16 displayP3 | 480×320 | 0.0078 | 0.0602 | — | pass |
| tone-cold | JPEG adobeRGB1998 | 480×320 | 0.0382 | 0.8510 | — | pass |
| tone-cold | TIFF8 adobeRGB1998 | 480×320 | 0.0382 | 0.8510 | — | pass |
| tone-cold | TIFF16 adobeRGB1998 | 480×320 | 0.0111 | 0.0593 | — | pass |
| curve-soft | preview | 480×320 | 0.0184 | 0.5493 | 0.2563 | pass |
| curve-soft | preview thumb | 240×160 | 0.1122 | 0.8582 | — | pass |
| curve-soft | detail | 279×164 | 0.0224 | 0.4830 | — | pass |
| curve-soft | thumb | 240×160 | 0.0188 | 0.5822 | — | pass |
| curve-soft | JPEG sRGB | 480×320 | 0.0164 | 0.4982 | — | pass |
| curve-soft | TIFF8 sRGB | 480×320 | 0.0164 | 0.4982 | — | pass |
| curve-soft | TIFF16 sRGB | 480×320 | 0.0122 | 0.0786 | — | pass |
| curve-soft | JPEG displayP3 | 480×320 | 0.0184 | 0.5493 | — | pass |
| curve-soft | TIFF8 displayP3 | 480×320 | 0.0184 | 0.5493 | — | pass |
| curve-soft | TIFF16 displayP3 | 480×320 | 0.0130 | 0.0810 | — | pass |
| curve-soft | JPEG adobeRGB1998 | 480×320 | 0.0222 | 0.5607 | — | pass |
| curve-soft | TIFF8 adobeRGB1998 | 480×320 | 0.0222 | 0.5607 | — | pass |
| curve-soft | TIFF16 adobeRGB1998 | 480×320 | 0.0170 | 0.0848 | — | pass |
| curve-strong | preview | 480×320 | 0.0202 | 0.5862 | 0.1563 | pass |
| curve-strong | preview thumb | 240×160 | 0.0997 | 0.8776 | — | pass |
| curve-strong | detail | 279×164 | 0.0231 | 0.4962 | — | pass |
| curve-strong | thumb | 240×160 | 0.0176 | 0.5235 | — | pass |
| curve-strong | JPEG sRGB | 480×320 | 0.0174 | 0.4824 | — | pass |
| curve-strong | TIFF8 sRGB | 480×320 | 0.0174 | 0.4824 | — | pass |
| curve-strong | TIFF16 sRGB | 480×320 | 0.0122 | 0.0773 | — | pass |
| curve-strong | JPEG displayP3 | 480×320 | 0.0202 | 0.5862 | — | pass |
| curve-strong | TIFF8 displayP3 | 480×320 | 0.0202 | 0.5862 | — | pass |
| curve-strong | TIFF16 displayP3 | 480×320 | 0.0131 | 0.0789 | — | pass |
| curve-strong | JPEG adobeRGB1998 | 480×320 | 0.0221 | 0.5981 | — | pass |
| curve-strong | TIFF8 adobeRGB1998 | 480×320 | 0.0221 | 0.5981 | — | pass |
| curve-strong | TIFF16 adobeRGB1998 | 480×320 | 0.0170 | 0.0834 | — | pass |
| curve-faded | preview | 480×320 | 0.0199 | 0.5890 | 0.3198 | pass |
| curve-faded | preview thumb | 240×160 | 0.1201 | 0.8178 | — | pass |
| curve-faded | detail | 279×164 | 0.0279 | 0.5541 | — | pass |
| curve-faded | thumb | 240×160 | 0.0215 | 0.5996 | — | pass |
| curve-faded | JPEG sRGB | 480×320 | 0.0162 | 0.4768 | — | pass |
| curve-faded | TIFF8 sRGB | 480×320 | 0.0162 | 0.4768 | — | pass |
| curve-faded | TIFF16 sRGB | 480×320 | 0.0132 | 0.0784 | — | pass |
| curve-faded | JPEG displayP3 | 480×320 | 0.0199 | 0.5890 | — | pass |
| curve-faded | TIFF8 displayP3 | 480×320 | 0.0199 | 0.5890 | — | pass |
| curve-faded | TIFF16 displayP3 | 480×320 | 0.0134 | 0.0786 | — | pass |
| curve-faded | JPEG adobeRGB1998 | 480×320 | 0.0236 | 0.6165 | — | pass |
| curve-faded | TIFF8 adobeRGB1998 | 480×320 | 0.0236 | 0.6165 | — | pass |
| curve-faded | TIFF16 adobeRGB1998 | 480×320 | 0.0177 | 0.0799 | — | pass |
| curve-bright | preview | 480×320 | 0.0191 | 0.5648 | 0.2490 | pass |
| curve-bright | preview thumb | 240×160 | 0.1129 | 0.8047 | — | pass |
| curve-bright | detail | 279×164 | 0.0231 | 0.4722 | — | pass |
| curve-bright | thumb | 240×160 | 0.0219 | 0.6256 | — | pass |
| curve-bright | JPEG sRGB | 480×320 | 0.0170 | 0.4924 | — | pass |
| curve-bright | TIFF8 sRGB | 480×320 | 0.0170 | 0.4924 | — | pass |
| curve-bright | TIFF16 sRGB | 480×320 | 0.0126 | 0.0829 | — | pass |
| curve-bright | JPEG displayP3 | 480×320 | 0.0191 | 0.5648 | — | pass |
| curve-bright | TIFF8 displayP3 | 480×320 | 0.0191 | 0.5648 | — | pass |
| curve-bright | TIFF16 displayP3 | 480×320 | 0.0134 | 0.0899 | — | pass |
| curve-bright | JPEG adobeRGB1998 | 480×320 | 0.0231 | 0.6075 | — | pass |
| curve-bright | TIFF8 adobeRGB1998 | 480×320 | 0.0231 | 0.6075 | — | pass |
| curve-bright | TIFF16 adobeRGB1998 | 480×320 | 0.0174 | 0.0954 | — | pass |
| curve-channels | preview | 407×258 | 0.0272 | 0.5568 | 0.1416 | pass |
| curve-channels | preview thumb | 240×153 | 0.0450 | 0.6583 | — | pass |
| curve-channels | detail | 237×132 | 0.0183 | 0.4166 | — | pass |
| curve-channels | thumb | 240×153 | 0.0298 | 0.6029 | — | pass |
| curve-channels | JPEG sRGB | 407×258 | 0.0228 | 0.4953 | — | pass |
| curve-channels | TIFF8 sRGB | 407×258 | 0.0228 | 0.4953 | — | pass |
| curve-channels | TIFF16 sRGB | 407×258 | 0.0181 | 0.0877 | — | pass |
| curve-channels | JPEG displayP3 | 407×258 | 0.0272 | 0.5568 | — | pass |
| curve-channels | TIFF8 displayP3 | 407×258 | 0.0272 | 0.5568 | — | pass |
| curve-channels | TIFF16 displayP3 | 407×258 | 0.0194 | 0.0911 | — | pass |
| curve-channels | JPEG adobeRGB1998 | 407×258 | 0.0351 | 0.6121 | — | pass |
| curve-channels | TIFF8 adobeRGB1998 | 407×258 | 0.0351 | 0.6121 | — | pass |
| curve-channels | TIFF16 adobeRGB1998 | 407×258 | 0.0227 | 0.0947 | — | pass |
| curve-mono | preview | 480×320 | 0.0552 | 0.9742 | 0.1563 | pass |
| curve-mono | preview thumb | 240×160 | 0.2202 | 1.2391 | — | pass |
| curve-mono | detail | 279×164 | 0.0935 | 0.9924 | — | pass |
| curve-mono | thumb | 240×160 | 0.1230 | 1.1716 | — | pass |
| curve-mono | JPEG sRGB | 480×320 | 0.0493 | 0.8236 | — | pass |
| curve-mono | TIFF8 sRGB | 480×320 | 0.0493 | 0.8236 | — | pass |
| curve-mono | TIFF16 sRGB | 480×320 | 0.0088 | 0.0523 | — | pass |
| curve-mono | JPEG displayP3 | 480×320 | 0.0552 | 0.9742 | — | pass |
| curve-mono | TIFF8 displayP3 | 480×320 | 0.0552 | 0.9742 | — | pass |
| curve-mono | TIFF16 displayP3 | 480×320 | 0.0090 | 0.0523 | — | pass |
| curve-mono | JPEG adobeRGB1998 | 480×320 | 0.0581 | 0.9799 | — | pass |
| curve-mono | TIFF8 adobeRGB1998 | 480×320 | 0.0581 | 0.9799 | — | pass |
| curve-mono | TIFF16 adobeRGB1998 | 480×320 | 0.0115 | 0.0501 | — | pass |
| roll-off | preview | 480×320 | 0.0180 | 0.5957 | 0.2197 | pass |
| roll-off | preview thumb | 240×160 | 0.1638 | 0.9797 | — | pass |
| roll-off | detail | 279×164 | 0.0231 | 0.5607 | — | pass |
| roll-off | thumb | 240×160 | 0.0197 | 0.6008 | — | pass |
| roll-off | JPEG sRGB | 480×320 | 0.0168 | 0.5327 | — | pass |
| roll-off | TIFF8 sRGB | 480×320 | 0.0168 | 0.5327 | — | pass |
| roll-off | TIFF16 sRGB | 480×320 | 0.0106 | 0.0667 | — | pass |
| roll-off | JPEG displayP3 | 480×320 | 0.0180 | 0.5957 | — | pass |
| roll-off | TIFF8 displayP3 | 480×320 | 0.0180 | 0.5957 | — | pass |
| roll-off | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0674 | — | pass |
| roll-off | JPEG adobeRGB1998 | 480×320 | 0.0926 | 1.1051 | — | pass |
| roll-off | TIFF8 adobeRGB1998 | 480×320 | 0.0926 | 1.1051 | — | pass |
| roll-off | TIFF16 adobeRGB1998 | 480×320 | 0.0150 | 0.0681 | — | pass |
| eight-colour | preview | 480×320 | 0.0196 | 0.5007 | 0.2148 | pass |
| eight-colour | preview thumb | 240×160 | 0.1129 | 0.8126 | — | pass |
| eight-colour | detail | 279×164 | 0.0267 | 0.4572 | — | pass |
| eight-colour | thumb | 240×160 | 0.0210 | 0.5416 | — | pass |
| eight-colour | JPEG sRGB | 480×320 | 0.0171 | 0.4503 | — | pass |
| eight-colour | TIFF8 sRGB | 480×320 | 0.0171 | 0.4503 | — | pass |
| eight-colour | TIFF16 sRGB | 480×320 | 0.0121 | 0.0991 | — | pass |
| eight-colour | JPEG displayP3 | 480×320 | 0.0196 | 0.5007 | — | pass |
| eight-colour | TIFF8 displayP3 | 480×320 | 0.0196 | 0.5007 | — | pass |
| eight-colour | TIFF16 displayP3 | 480×320 | 0.0128 | 0.1012 | — | pass |
| eight-colour | JPEG adobeRGB1998 | 480×320 | 0.0230 | 0.5590 | — | pass |
| eight-colour | TIFF8 adobeRGB1998 | 480×320 | 0.0230 | 0.5590 | — | pass |
| eight-colour | TIFF16 adobeRGB1998 | 480×320 | 0.0169 | 0.1055 | — | pass |
| paused-groups | preview | 480×320 | 0.0012 | 0.0000 | 0.1831 | pass |
| paused-groups | preview thumb | 240×160 | 0.1139 | 0.9009 | — | pass |
| paused-groups | detail | 279×164 | 0.0019 | 0.0000 | — | pass |
| paused-groups | thumb | 240×160 | 0.0011 | 0.0000 | — | pass |
| paused-groups | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| paused-groups | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| paused-groups | TIFF16 sRGB | 480×320 | 0.0000 | 0.0007 | — | pass |
| paused-groups | JPEG displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| paused-groups | TIFF8 displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| paused-groups | TIFF16 displayP3 | 480×320 | 0.0012 | 0.0052 | — | pass |
| paused-groups | JPEG adobeRGB1998 | 480×320 | 0.0136 | 0.4439 | — | pass |
| paused-groups | TIFF8 adobeRGB1998 | 480×320 | 0.0136 | 0.4439 | — | pass |
| paused-groups | TIFF16 adobeRGB1998 | 480×320 | 0.0080 | 0.0158 | — | pass |
| transparent | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| transparent | preview thumb | 240×160 | 0.1210 | 0.8786 | — | pass |
| transparent | detail | 279×164 | 0.0195 | 0.4332 | — | pass |
| transparent | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| transparent | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| transparent | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| transparent | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| transparent | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| transparent | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| transparent | TIFF16 displayP3 | 480×320 | 0.0102 | 0.0729 | — | pass |
| transparent | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| transparent | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| transparent | TIFF16 adobeRGB1998 | 480×320 | 0.0144 | 0.0791 | — | pass |
| straighten | preview | 414×276 | 0.0224 | 0.6107 | 0.0488 | pass |
| straighten | preview thumb | 240×160 | 0.0348 | 0.6584 | — | pass |
| straighten | detail | 241×142 | 0.0165 | 0.4029 | — | pass |
| straighten | thumb | 240×160 | 0.0220 | 0.6039 | — | pass |
| straighten | JPEG sRGB | 414×276 | 0.0176 | 0.5077 | — | pass |
| straighten | TIFF8 sRGB | 414×276 | 0.0176 | 0.5077 | — | pass |
| straighten | TIFF16 sRGB | 414×276 | 0.0126 | 0.0740 | — | pass |
| straighten | JPEG displayP3 | 414×276 | 0.0224 | 0.6107 | — | pass |
| straighten | TIFF8 displayP3 | 414×276 | 0.0224 | 0.6107 | — | pass |
| straighten | TIFF16 displayP3 | 414×276 | 0.0138 | 0.0834 | — | pass |
| straighten | JPEG adobeRGB1998 | 414×276 | 0.0268 | 0.6410 | — | pass |
| straighten | TIFF8 adobeRGB1998 | 414×276 | 0.0268 | 0.6410 | — | pass |
| straighten | TIFF16 adobeRGB1998 | 414×276 | 0.0167 | 0.0886 | — | pass |
| keystone | preview | 404×269 | 0.0231 | 0.6183 | 0.1343 | pass |
| keystone | preview thumb | 240×160 | 0.0362 | 0.6512 | — | pass |
| keystone | detail | 235×138 | 0.0214 | 0.5168 | — | pass |
| keystone | thumb | 240×160 | 0.0241 | 0.6264 | — | pass |
| keystone | JPEG sRGB | 404×269 | 0.0193 | 0.5241 | — | pass |
| keystone | TIFF8 sRGB | 404×269 | 0.0193 | 0.5241 | — | pass |
| keystone | TIFF16 sRGB | 404×269 | 0.0129 | 0.0770 | — | pass |
| keystone | JPEG displayP3 | 404×269 | 0.0231 | 0.6183 | — | pass |
| keystone | TIFF8 displayP3 | 404×269 | 0.0231 | 0.6183 | — | pass |
| keystone | TIFF16 displayP3 | 404×269 | 0.0142 | 0.0842 | — | pass |
| keystone | JPEG adobeRGB1998 | 404×269 | 0.0282 | 0.6539 | — | pass |
| keystone | TIFF8 adobeRGB1998 | 404×269 | 0.0282 | 0.6539 | — | pass |
| keystone | TIFF16 adobeRGB1998 | 404×269 | 0.0171 | 0.0872 | — | pass |
| rotate-0-flip | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| rotate-0-flip | preview thumb | 240×160 | 0.1234 | 0.8972 | — | pass |
| rotate-0-flip | detail | 279×164 | 0.0198 | 0.4284 | — | pass |
| rotate-0-flip | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| rotate-0-flip | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| rotate-0-flip | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| rotate-0-flip | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| rotate-0-flip | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| rotate-0-flip | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| rotate-0-flip | TIFF16 displayP3 | 480×320 | 0.0103 | 0.0729 | — | pass |
| rotate-0-flip | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| rotate-0-flip | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| rotate-0-flip | TIFF16 adobeRGB1998 | 480×320 | 0.0145 | 0.0791 | — | pass |
| rotate-0-hide | preview | 407×258 | 0.0245 | 0.6094 | 0.2295 | pass |
| rotate-0-hide | preview thumb | 240×153 | 0.0387 | 0.6432 | — | pass |
| rotate-0-hide | detail | 237×132 | 0.0163 | 0.3992 | — | pass |
| rotate-0-hide | thumb | 240×153 | 0.0229 | 0.6237 | — | pass |
| rotate-0-hide | JPEG sRGB | 407×258 | 0.0195 | 0.5187 | — | pass |
| rotate-0-hide | TIFF8 sRGB | 407×258 | 0.0195 | 0.5187 | — | pass |
| rotate-0-hide | TIFF16 sRGB | 407×258 | 0.0137 | 0.0727 | — | pass |
| rotate-0-hide | JPEG displayP3 | 407×258 | 0.0245 | 0.6094 | — | pass |
| rotate-0-hide | TIFF8 displayP3 | 407×258 | 0.0245 | 0.6094 | — | pass |
| rotate-0-hide | TIFF16 displayP3 | 407×258 | 0.0149 | 0.0808 | — | pass |
| rotate-0-hide | JPEG adobeRGB1998 | 407×258 | 0.0287 | 0.6450 | — | pass |
| rotate-0-hide | TIFF8 adobeRGB1998 | 407×258 | 0.0287 | 0.6450 | — | pass |
| rotate-0-hide | TIFF16 adobeRGB1998 | 407×258 | 0.0172 | 0.0892 | — | pass |
| rotate-1-flip | preview | 320×480 | 0.0168 | 0.5220 | 0.0806 | pass |
| rotate-1-flip | preview thumb | 160×240 | 0.1242 | 0.9029 | — | pass |
| rotate-1-flip | detail | 186×246 | 0.0242 | 0.5957 | — | pass |
| rotate-1-flip | thumb | 160×240 | 0.0151 | 0.4602 | — | pass |
| rotate-1-flip | JPEG sRGB | 320×480 | 0.0133 | 0.4659 | — | pass |
| rotate-1-flip | TIFF8 sRGB | 320×480 | 0.0133 | 0.4659 | — | pass |
| rotate-1-flip | TIFF16 sRGB | 320×480 | 0.0093 | 0.0678 | — | pass |
| rotate-1-flip | JPEG displayP3 | 320×480 | 0.0168 | 0.5220 | — | pass |
| rotate-1-flip | TIFF8 displayP3 | 320×480 | 0.0168 | 0.5220 | — | pass |
| rotate-1-flip | TIFF16 displayP3 | 320×480 | 0.0103 | 0.0729 | — | pass |
| rotate-1-flip | JPEG adobeRGB1998 | 320×480 | 0.0196 | 0.5744 | — | pass |
| rotate-1-flip | TIFF8 adobeRGB1998 | 320×480 | 0.0196 | 0.5744 | — | pass |
| rotate-1-flip | TIFF16 adobeRGB1998 | 320×480 | 0.0145 | 0.0791 | — | pass |
| rotate-1-hide | preview | 258×407 | 0.0245 | 0.6094 | 0.0879 | pass |
| rotate-1-hide | preview thumb | 153×240 | 0.0387 | 0.6432 | — | pass |
| rotate-1-hide | detail | 151×209 | 0.0152 | 0.3773 | — | pass |
| rotate-1-hide | thumb | 153×240 | 0.0229 | 0.6237 | — | pass |
| rotate-1-hide | JPEG sRGB | 258×407 | 0.0195 | 0.5187 | — | pass |
| rotate-1-hide | TIFF8 sRGB | 258×407 | 0.0195 | 0.5187 | — | pass |
| rotate-1-hide | TIFF16 sRGB | 258×407 | 0.0137 | 0.0727 | — | pass |
| rotate-1-hide | JPEG displayP3 | 258×407 | 0.0245 | 0.6094 | — | pass |
| rotate-1-hide | TIFF8 displayP3 | 258×407 | 0.0245 | 0.6094 | — | pass |
| rotate-1-hide | TIFF16 displayP3 | 258×407 | 0.0149 | 0.0808 | — | pass |
| rotate-1-hide | JPEG adobeRGB1998 | 258×407 | 0.0287 | 0.6450 | — | pass |
| rotate-1-hide | TIFF8 adobeRGB1998 | 258×407 | 0.0287 | 0.6450 | — | pass |
| rotate-1-hide | TIFF16 adobeRGB1998 | 258×407 | 0.0172 | 0.0892 | — | pass |
| rotate-2-flip | preview | 480×320 | 0.0168 | 0.5220 | 0.1587 | pass |
| rotate-2-flip | preview thumb | 240×160 | 0.1226 | 0.8959 | — | pass |
| rotate-2-flip | detail | 279×164 | 0.0163 | 0.3996 | — | pass |
| rotate-2-flip | thumb | 240×160 | 0.0151 | 0.4602 | — | pass |
| rotate-2-flip | JPEG sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| rotate-2-flip | TIFF8 sRGB | 480×320 | 0.0133 | 0.4659 | — | pass |
| rotate-2-flip | TIFF16 sRGB | 480×320 | 0.0093 | 0.0678 | — | pass |
| rotate-2-flip | JPEG displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| rotate-2-flip | TIFF8 displayP3 | 480×320 | 0.0168 | 0.5220 | — | pass |
| rotate-2-flip | TIFF16 displayP3 | 480×320 | 0.0103 | 0.0729 | — | pass |
| rotate-2-flip | JPEG adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| rotate-2-flip | TIFF8 adobeRGB1998 | 480×320 | 0.0196 | 0.5744 | — | pass |
| rotate-2-flip | TIFF16 adobeRGB1998 | 480×320 | 0.0145 | 0.0791 | — | pass |
| rotate-2-hide | preview | 407×258 | 0.0245 | 0.6094 | 0.2246 | pass |
| rotate-2-hide | preview thumb | 240×153 | 0.0358 | 0.6478 | — | pass |
| rotate-2-hide | detail | 237×132 | 0.0136 | 0.3489 | — | pass |
| rotate-2-hide | thumb | 240×153 | 0.0234 | 0.6237 | — | pass |
| rotate-2-hide | JPEG sRGB | 407×258 | 0.0195 | 0.5187 | — | pass |
| rotate-2-hide | TIFF8 sRGB | 407×258 | 0.0195 | 0.5187 | — | pass |
| rotate-2-hide | TIFF16 sRGB | 407×258 | 0.0137 | 0.0727 | — | pass |
| rotate-2-hide | JPEG displayP3 | 407×258 | 0.0245 | 0.6094 | — | pass |
| rotate-2-hide | TIFF8 displayP3 | 407×258 | 0.0245 | 0.6094 | — | pass |
| rotate-2-hide | TIFF16 displayP3 | 407×258 | 0.0149 | 0.0808 | — | pass |
| rotate-2-hide | JPEG adobeRGB1998 | 407×258 | 0.0287 | 0.6450 | — | pass |
| rotate-2-hide | TIFF8 adobeRGB1998 | 407×258 | 0.0287 | 0.6450 | — | pass |
| rotate-2-hide | TIFF16 adobeRGB1998 | 407×258 | 0.0172 | 0.0892 | — | pass |
| rotate-3-flip | preview | 320×480 | 0.0168 | 0.5220 | 0.0806 | pass |
| rotate-3-flip | preview thumb | 160×240 | 0.1235 | 0.9010 | — | pass |
| rotate-3-flip | detail | 186×246 | 0.0178 | 0.4197 | — | pass |
| rotate-3-flip | thumb | 160×240 | 0.0151 | 0.4602 | — | pass |
| rotate-3-flip | JPEG sRGB | 320×480 | 0.0133 | 0.4659 | — | pass |
| rotate-3-flip | TIFF8 sRGB | 320×480 | 0.0133 | 0.4659 | — | pass |
| rotate-3-flip | TIFF16 sRGB | 320×480 | 0.0093 | 0.0678 | — | pass |
| rotate-3-flip | JPEG displayP3 | 320×480 | 0.0168 | 0.5220 | — | pass |
| rotate-3-flip | TIFF8 displayP3 | 320×480 | 0.0168 | 0.5220 | — | pass |
| rotate-3-flip | TIFF16 displayP3 | 320×480 | 0.0103 | 0.0729 | — | pass |
| rotate-3-flip | JPEG adobeRGB1998 | 320×480 | 0.0196 | 0.5744 | — | pass |
| rotate-3-flip | TIFF8 adobeRGB1998 | 320×480 | 0.0196 | 0.5744 | — | pass |
| rotate-3-flip | TIFF16 adobeRGB1998 | 320×480 | 0.0145 | 0.0791 | — | pass |
| rotate-3-hide | preview | 258×407 | 0.0245 | 0.6094 | 0.1709 | pass |
| rotate-3-hide | preview thumb | 153×240 | 0.0358 | 0.6478 | — | pass |
| rotate-3-hide | detail | 151×209 | 0.0175 | 0.4200 | — | pass |
| rotate-3-hide | thumb | 153×240 | 0.0234 | 0.6237 | — | pass |
| rotate-3-hide | JPEG sRGB | 258×407 | 0.0195 | 0.5187 | — | pass |
| rotate-3-hide | TIFF8 sRGB | 258×407 | 0.0195 | 0.5187 | — | pass |
| rotate-3-hide | TIFF16 sRGB | 258×407 | 0.0137 | 0.0727 | — | pass |
| rotate-3-hide | JPEG displayP3 | 258×407 | 0.0245 | 0.6094 | — | pass |
| rotate-3-hide | TIFF8 displayP3 | 258×407 | 0.0245 | 0.6094 | — | pass |
| rotate-3-hide | TIFF16 displayP3 | 258×407 | 0.0149 | 0.0808 | — | pass |
| rotate-3-hide | JPEG adobeRGB1998 | 258×407 | 0.0287 | 0.6450 | — | pass |
| rotate-3-hide | TIFF8 adobeRGB1998 | 258×407 | 0.0287 | 0.6450 | — | pass |
| rotate-3-hide | TIFF16 adobeRGB1998 | 258×407 | 0.0172 | 0.0892 | — | pass |
| crop-original | preview | 285×181 | 0.0183 | 0.4204 | 0.1880 | pass |
| crop-original | preview thumb | 240×153 | 0.0281 | 0.4598 | — | pass |
| crop-original | detail | 166×93 | 0.0132 | 0.3640 | — | pass |
| crop-original | thumb | 240×153 | 0.0190 | 0.4301 | — | pass |
| crop-original | JPEG sRGB | 285×181 | 0.0152 | 0.3812 | — | pass |
| crop-original | TIFF8 sRGB | 285×181 | 0.0152 | 0.3812 | — | pass |
| crop-original | TIFF16 sRGB | 285×181 | 0.0124 | 0.0502 | — | pass |
| crop-original | JPEG displayP3 | 285×181 | 0.0183 | 0.4204 | — | pass |
| crop-original | TIFF8 displayP3 | 285×181 | 0.0183 | 0.4204 | — | pass |
| crop-original | TIFF16 displayP3 | 285×181 | 0.0130 | 0.0514 | — | pass |
| crop-original | JPEG adobeRGB1998 | 285×181 | 0.0214 | 0.4629 | — | pass |
| crop-original | TIFF8 adobeRGB1998 | 285×181 | 0.0214 | 0.4629 | — | pass |
| crop-original | TIFF16 adobeRGB1998 | 285×181 | 0.0149 | 0.0550 | — | pass |
| crop-ratio3x2 | preview | 278×185 | 0.0185 | 0.4220 | 0.1709 | pass |
| crop-ratio3x2 | preview thumb | 240×160 | 0.0326 | 0.4989 | — | pass |
| crop-ratio3x2 | detail | 162×96 | 0.0138 | 0.3682 | — | pass |
| crop-ratio3x2 | thumb | 240×160 | 0.0184 | 0.4376 | — | pass |
| crop-ratio3x2 | JPEG sRGB | 278×185 | 0.0153 | 0.3837 | — | pass |
| crop-ratio3x2 | TIFF8 sRGB | 278×185 | 0.0153 | 0.3837 | — | pass |
| crop-ratio3x2 | TIFF16 sRGB | 278×185 | 0.0126 | 0.0512 | — | pass |
| crop-ratio3x2 | JPEG displayP3 | 278×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio3x2 | TIFF8 displayP3 | 278×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio3x2 | TIFF16 displayP3 | 278×185 | 0.0131 | 0.0524 | — | pass |
| crop-ratio3x2 | JPEG adobeRGB1998 | 278×185 | 0.0218 | 0.4690 | — | pass |
| crop-ratio3x2 | TIFF8 adobeRGB1998 | 278×185 | 0.0218 | 0.4690 | — | pass |
| crop-ratio3x2 | TIFF16 adobeRGB1998 | 278×185 | 0.0151 | 0.0557 | — | pass |
| crop-ratio4x3 | preview | 248×185 | 0.0186 | 0.4216 | 0.2271 | pass |
| crop-ratio4x3 | preview thumb | 240×180 | 0.0326 | 0.5468 | — | pass |
| crop-ratio4x3 | detail | 144×96 | 0.0142 | 0.3825 | — | pass |
| crop-ratio4x3 | thumb | 240×180 | 0.0169 | 0.4038 | — | pass |
| crop-ratio4x3 | JPEG sRGB | 248×185 | 0.0148 | 0.3798 | — | pass |
| crop-ratio4x3 | TIFF8 sRGB | 248×185 | 0.0148 | 0.3798 | — | pass |
| crop-ratio4x3 | TIFF16 sRGB | 248×185 | 0.0125 | 0.0514 | — | pass |
| crop-ratio4x3 | JPEG displayP3 | 248×185 | 0.0186 | 0.4216 | — | pass |
| crop-ratio4x3 | TIFF8 displayP3 | 248×185 | 0.0186 | 0.4216 | — | pass |
| crop-ratio4x3 | TIFF16 displayP3 | 248×185 | 0.0129 | 0.0523 | — | pass |
| crop-ratio4x3 | JPEG adobeRGB1998 | 248×185 | 0.0214 | 0.4697 | — | pass |
| crop-ratio4x3 | TIFF8 adobeRGB1998 | 248×185 | 0.0214 | 0.4697 | — | pass |
| crop-ratio4x3 | TIFF16 adobeRGB1998 | 248×185 | 0.0147 | 0.0550 | — | pass |
| crop-ratio5x4 | preview | 232×185 | 0.0185 | 0.4220 | 0.2295 | pass |
| crop-ratio5x4 | preview thumb | 232×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio5x4 | detail | 135×96 | 0.0143 | 0.3891 | — | pass |
| crop-ratio5x4 | thumb | 232×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio5x4 | JPEG sRGB | 232×185 | 0.0148 | 0.3796 | — | pass |
| crop-ratio5x4 | TIFF8 sRGB | 232×185 | 0.0148 | 0.3796 | — | pass |
| crop-ratio5x4 | TIFF16 sRGB | 232×185 | 0.0125 | 0.0513 | — | pass |
| crop-ratio5x4 | JPEG displayP3 | 232×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio5x4 | TIFF8 displayP3 | 232×185 | 0.0185 | 0.4220 | — | pass |
| crop-ratio5x4 | TIFF16 displayP3 | 232×185 | 0.0130 | 0.0525 | — | pass |
| crop-ratio5x4 | JPEG adobeRGB1998 | 232×185 | 0.0215 | 0.4702 | — | pass |
| crop-ratio5x4 | TIFF8 adobeRGB1998 | 232×185 | 0.0215 | 0.4702 | — | pass |
| crop-ratio5x4 | TIFF16 adobeRGB1998 | 232×185 | 0.0148 | 0.0552 | — | pass |
| crop-square | preview | 186×185 | 0.0195 | 0.4318 | 0.2271 | pass |
| crop-square | preview thumb | 186×185 | 0.0195 | 0.4318 | — | pass |
| crop-square | detail | 109×96 | 0.0143 | 0.3758 | — | pass |
| crop-square | thumb | 186×185 | 0.0195 | 0.4318 | — | pass |
| crop-square | JPEG sRGB | 186×185 | 0.0143 | 0.3798 | — | pass |
| crop-square | TIFF8 sRGB | 186×185 | 0.0143 | 0.3798 | — | pass |
| crop-square | TIFF16 sRGB | 186×185 | 0.0127 | 0.0511 | — | pass |
| crop-square | JPEG displayP3 | 186×185 | 0.0195 | 0.4318 | — | pass |
| crop-square | TIFF8 displayP3 | 186×185 | 0.0195 | 0.4318 | — | pass |
| crop-square | TIFF16 displayP3 | 186×185 | 0.0134 | 0.0526 | — | pass |
| crop-square | JPEG adobeRGB1998 | 186×185 | 0.0219 | 0.4775 | — | pass |
| crop-square | TIFF8 adobeRGB1998 | 186×185 | 0.0219 | 0.4775 | — | pass |
| crop-square | TIFF16 adobeRGB1998 | 186×185 | 0.0153 | 0.0556 | — | pass |
| crop-ratio16x9 | preview | 285×161 | 0.0168 | 0.4007 | 0.2148 | pass |
| crop-ratio16x9 | preview thumb | 240×136 | 0.0256 | 0.4400 | — | pass |
| crop-ratio16x9 | detail | 166×83 | 0.0127 | 0.3588 | — | pass |
| crop-ratio16x9 | thumb | 240×136 | 0.0178 | 0.4292 | — | pass |
| crop-ratio16x9 | JPEG sRGB | 285×161 | 0.0134 | 0.3661 | — | pass |
| crop-ratio16x9 | TIFF8 sRGB | 285×161 | 0.0134 | 0.3661 | — | pass |
| crop-ratio16x9 | TIFF16 sRGB | 285×161 | 0.0116 | 0.0496 | — | pass |
| crop-ratio16x9 | JPEG displayP3 | 285×161 | 0.0168 | 0.4007 | — | pass |
| crop-ratio16x9 | TIFF8 displayP3 | 285×161 | 0.0168 | 0.4007 | — | pass |
| crop-ratio16x9 | TIFF16 displayP3 | 285×161 | 0.0122 | 0.0509 | — | pass |
| crop-ratio16x9 | JPEG adobeRGB1998 | 285×161 | 0.0180 | 0.4301 | — | pass |
| crop-ratio16x9 | TIFF8 adobeRGB1998 | 285×161 | 0.0180 | 0.4301 | — | pass |
| crop-ratio16x9 | TIFF16 adobeRGB1998 | 285×161 | 0.0135 | 0.0539 | — | pass |
| crop-ratio6x7 | preview | 217×185 | 0.0189 | 0.4260 | 0.3735 | pass |
| crop-ratio6x7 | preview thumb | 217×185 | 0.0189 | 0.4260 | — | pass |
| crop-ratio6x7 | detail | 127×96 | 0.0145 | 0.3898 | — | pass |
| crop-ratio6x7 | thumb | 217×185 | 0.0189 | 0.4260 | — | pass |
| crop-ratio6x7 | JPEG sRGB | 217×185 | 0.0147 | 0.3794 | — | pass |
| crop-ratio6x7 | TIFF8 sRGB | 217×185 | 0.0147 | 0.3794 | — | pass |
| crop-ratio6x7 | TIFF16 sRGB | 217×185 | 0.0126 | 0.0514 | — | pass |
| crop-ratio6x7 | JPEG displayP3 | 217×185 | 0.0189 | 0.4260 | — | pass |
| crop-ratio6x7 | TIFF8 displayP3 | 217×185 | 0.0189 | 0.4260 | — | pass |
| crop-ratio6x7 | TIFF16 displayP3 | 217×185 | 0.0131 | 0.0526 | — | pass |
| crop-ratio6x7 | JPEG adobeRGB1998 | 217×185 | 0.0218 | 0.4704 | — | pass |
| crop-ratio6x7 | TIFF8 adobeRGB1998 | 217×185 | 0.0218 | 0.4704 | — | pass |
| crop-ratio6x7 | TIFF16 adobeRGB1998 | 217×185 | 0.0149 | 0.0555 | — | pass |
| crop-free | preview | 285×185 | 0.0187 | 0.4231 | 0.1685 | pass |
| crop-free | preview thumb | 240×156 | 0.0285 | 0.4746 | — | pass |
| crop-free | detail | 166×96 | 0.0139 | 0.3640 | — | pass |
| crop-free | thumb | 240×156 | 0.0204 | 0.4487 | — | pass |
| crop-free | JPEG sRGB | 285×185 | 0.0152 | 0.3839 | — | pass |
| crop-free | TIFF8 sRGB | 285×185 | 0.0152 | 0.3839 | — | pass |
| crop-free | TIFF16 sRGB | 285×185 | 0.0127 | 0.0512 | — | pass |
| crop-free | JPEG displayP3 | 285×185 | 0.0187 | 0.4231 | — | pass |
| crop-free | TIFF8 displayP3 | 285×185 | 0.0187 | 0.4231 | — | pass |
| crop-free | TIFF16 displayP3 | 285×185 | 0.0132 | 0.0525 | — | pass |
| crop-free | JPEG adobeRGB1998 | 285×185 | 0.0220 | 0.4701 | — | pass |
| crop-free | TIFF8 adobeRGB1998 | 285×185 | 0.0220 | 0.4701 | — | pass |
| crop-free | TIFF16 adobeRGB1998 | 285×185 | 0.0152 | 0.0564 | — | pass |
| masked-crop | preview | 282×424 | 0.0443 | 0.4214 | 0.1050 | pass |
| masked-crop | preview thumb | 160×240 | 0.0495 | 0.6145 | — | pass |
| masked-crop | detail | 165×217 | 0.0210 | 0.3884 | — | pass |
| masked-crop | thumb | 160×240 | 0.0543 | 0.6834 | — | pass |
| masked-crop | JPEG sRGB | 282×424 | 0.0422 | 0.3707 | — | pass |
| masked-crop | TIFF8 sRGB | 282×424 | 0.0422 | 0.3707 | — | pass |
| masked-crop | TIFF16 sRGB | 282×424 | 0.0412 | 0.0609 | — | pass |
| masked-crop | JPEG displayP3 | 282×424 | 0.0443 | 0.4214 | — | pass |
| masked-crop | TIFF8 displayP3 | 282×424 | 0.0443 | 0.4214 | — | pass |
| masked-crop | TIFF16 displayP3 | 282×424 | 0.0417 | 0.0673 | — | pass |
| masked-crop | JPEG adobeRGB1998 | 282×424 | 0.0449 | 0.4442 | — | pass |
| masked-crop | TIFF8 adobeRGB1998 | 282×424 | 0.0449 | 0.4442 | — | pass |
| masked-crop | TIFF16 adobeRGB1998 | 282×424 | 0.0479 | 0.0739 | — | pass |
| level-edge | preview | 432×288 | 0.0089 | 0.3336 | 0.0391 | pass |
| level-edge | preview thumb | 240×160 | 0.0133 | 0.4083 | — | pass |
| level-edge | detail | 251×148 | 0.0140 | 0.3716 | — | pass |
| level-edge | thumb | 240×160 | 0.0090 | 0.3361 | — | pass |
| level-edge | JPEG sRGB | 432×288 | 0.0079 | 0.3066 | — | pass |
| level-edge | TIFF8 sRGB | 432×288 | 0.0079 | 0.3066 | — | pass |
| level-edge | TIFF16 sRGB | 432×288 | 0.0065 | 0.0473 | — | pass |
| level-edge | JPEG displayP3 | 432×288 | 0.0089 | 0.3336 | — | pass |
| level-edge | TIFF8 displayP3 | 432×288 | 0.0089 | 0.3336 | — | pass |
| level-edge | TIFF16 displayP3 | 432×288 | 0.0071 | 0.0483 | — | pass |
| level-edge | JPEG adobeRGB1998 | 432×288 | 0.0118 | 0.3747 | — | pass |
| level-edge | TIFF8 adobeRGB1998 | 432×288 | 0.0118 | 0.3747 | — | pass |
| level-edge | TIFF16 adobeRGB1998 | 432×288 | 0.0127 | 0.0515 | — | pass |
| level-cut | preview | 402×225 | 0.0252 | 0.6211 | 0.0366 | pass |
| level-cut | preview thumb | 240×135 | 0.0374 | 0.6565 | — | pass |
| level-cut | detail | 234×115 | 0.0180 | 0.4134 | — | pass |
| level-cut | thumb | 240×135 | 0.0258 | 0.6214 | — | pass |
| level-cut | JPEG sRGB | 402×225 | 0.0200 | 0.5127 | — | pass |
| level-cut | TIFF8 sRGB | 402×225 | 0.0200 | 0.5127 | — | pass |
| level-cut | TIFF16 sRGB | 402×225 | 0.0144 | 0.0691 | — | pass |
| level-cut | JPEG displayP3 | 402×225 | 0.0252 | 0.6211 | — | pass |
| level-cut | TIFF8 displayP3 | 402×225 | 0.0252 | 0.6211 | — | pass |
| level-cut | TIFF16 displayP3 | 402×225 | 0.0156 | 0.0719 | — | pass |
| level-cut | JPEG adobeRGB1998 | 402×225 | 0.0297 | 0.6478 | — | pass |
| level-cut | TIFF8 adobeRGB1998 | 402×225 | 0.0297 | 0.6478 | — | pass |
| level-cut | TIFF16 adobeRGB1998 | 402×225 | 0.0178 | 0.0729 | — | pass |
| level-whole | preview | 506×360 | 0.0122 | 0.4292 | 0.0366 | pass |
| level-whole | preview thumb | 240×171 | 0.0201 | 0.5940 | — | pass |
| level-whole | detail | 294×185 | 0.0179 | 0.4470 | — | pass |
| level-whole | thumb | 240×171 | 0.0122 | 0.4303 | — | pass |
| level-whole | JPEG sRGB | 506×360 | 0.0110 | 0.3988 | — | pass |
| level-whole | TIFF8 sRGB | 506×360 | 0.0110 | 0.3988 | — | pass |
| level-whole | TIFF16 sRGB | 506×360 | 0.0078 | 0.0688 | — | pass |
| level-whole | JPEG displayP3 | 506×360 | 0.0122 | 0.4292 | — | pass |
| level-whole | TIFF8 displayP3 | 506×360 | 0.0122 | 0.4292 | — | pass |
| level-whole | TIFF16 displayP3 | 506×360 | 0.0082 | 0.0740 | — | pass |
| level-whole | JPEG adobeRGB1998 | 506×360 | 0.0156 | 0.5121 | — | pass |
| level-whole | TIFF8 adobeRGB1998 | 506×360 | 0.0156 | 0.5121 | — | pass |
| level-whole | TIFF16 adobeRGB1998 | 506×360 | 0.0096 | 0.0775 | — | pass |
| level-whole-keystone | preview | 537×336 | 0.0128 | 0.4578 | 0.0269 | pass |
| level-whole-keystone | preview thumb | 240×151 | 0.0190 | 0.5892 | — | pass |
| level-whole-keystone | detail | 312×172 | 0.0208 | 0.6022 | — | pass |
| level-whole-keystone | thumb | 240×151 | 0.0127 | 0.4506 | — | pass |
| level-whole-keystone | JPEG sRGB | 537×336 | 0.0121 | 0.4630 | — | pass |
| level-whole-keystone | TIFF8 sRGB | 537×336 | 0.0121 | 0.4630 | — | pass |
| level-whole-keystone | TIFF16 sRGB | 537×336 | 0.0085 | 0.0787 | — | pass |
| level-whole-keystone | JPEG displayP3 | 537×336 | 0.0128 | 0.4578 | — | pass |
| level-whole-keystone | TIFF8 displayP3 | 537×336 | 0.0128 | 0.4578 | — | pass |
| level-whole-keystone | TIFF16 displayP3 | 537×336 | 0.0089 | 0.0837 | — | pass |
| level-whole-keystone | JPEG adobeRGB1998 | 537×336 | 0.0168 | 0.5662 | — | pass |
| level-whole-keystone | TIFF8 adobeRGB1998 | 537×336 | 0.0168 | 0.5662 | — | pass |
| level-whole-keystone | TIFF16 adobeRGB1998 | 537×336 | 0.0102 | 0.0868 | — | pass |
| level-whole-cut | preview | 352×501 | 0.0126 | 0.4418 | 0.0293 | pass |
| level-whole-cut | preview thumb | 169×240 | 0.0202 | 0.5893 | — | pass |
| level-whole-cut | detail | 205×256 | 0.0170 | 0.4385 | — | pass |
| level-whole-cut | thumb | 169×240 | 0.0127 | 0.4419 | — | pass |
| level-whole-cut | JPEG sRGB | 352×501 | 0.0112 | 0.4082 | — | pass |
| level-whole-cut | TIFF8 sRGB | 352×501 | 0.0112 | 0.4082 | — | pass |
| level-whole-cut | TIFF16 sRGB | 352×501 | 0.0080 | 0.0677 | — | pass |
| level-whole-cut | JPEG displayP3 | 352×501 | 0.0126 | 0.4418 | — | pass |
| level-whole-cut | TIFF8 displayP3 | 352×501 | 0.0126 | 0.4418 | — | pass |
| level-whole-cut | TIFF16 displayP3 | 352×501 | 0.0085 | 0.0724 | — | pass |
| level-whole-cut | JPEG adobeRGB1998 | 352×501 | 0.0163 | 0.5431 | — | pass |
| level-whole-cut | TIFF8 adobeRGB1998 | 352×501 | 0.0163 | 0.5431 | — | pass |
| level-whole-cut | TIFF16 adobeRGB1998 | 352×501 | 0.0099 | 0.0758 | — | pass |
| level-negative-scanFirst | preview | 263×205 | 0.0410 | 0.6865 | 0.2637 | pass |
| level-negative-scanFirst | preview thumb | 240×188 | 0.0600 | 0.7555 | — | pass |
| level-negative-scanFirst | detail | 154×105 | 0.0375 | 0.5194 | — | pass |
| level-negative-scanFirst | thumb | 240×188 | 0.0407 | 0.6772 | — | pass |
| level-negative-scanFirst | JPEG sRGB | 263×205 | 0.0278 | 0.5372 | — | pass |
| level-negative-scanFirst | TIFF8 sRGB | 263×205 | 0.0278 | 0.5372 | — | pass |
| level-negative-scanFirst | TIFF16 sRGB | 263×205 | 0.0202 | 0.0771 | — | pass |
| level-negative-scanFirst | JPEG displayP3 | 263×205 | 0.0410 | 0.6865 | — | pass |
| level-negative-scanFirst | TIFF8 displayP3 | 263×205 | 0.0410 | 0.6865 | — | pass |
| level-negative-scanFirst | TIFF16 displayP3 | 263×205 | 0.0242 | 0.0774 | — | pass |
| level-negative-scanFirst | JPEG adobeRGB1998 | 263×205 | 0.0583 | 0.8583 | — | pass |
| level-negative-scanFirst | TIFF8 adobeRGB1998 | 263×205 | 0.0583 | 0.8583 | — | pass |
| level-negative-scanFirst | TIFF16 adobeRGB1998 | 263×205 | 0.0277 | 0.0791 | — | pass |
| level-negative-wholeScan | preview | 299×245 | 0.0399 | 0.6731 | 0.2246 | pass |
| level-negative-wholeScan | preview thumb | 240×197 | 0.0580 | 0.7760 | — | pass |
| level-negative-wholeScan | detail | 175×126 | 0.0422 | 0.6458 | — | pass |
| level-negative-wholeScan | thumb | 240×197 | 0.0407 | 0.6711 | — | pass |
| level-negative-wholeScan | JPEG sRGB | 299×245 | 0.0280 | 0.5405 | — | pass |
| level-negative-wholeScan | TIFF8 sRGB | 299×245 | 0.0280 | 0.5405 | — | pass |
| level-negative-wholeScan | TIFF16 sRGB | 299×245 | 0.0216 | 0.0749 | — | pass |
| level-negative-wholeScan | JPEG displayP3 | 299×245 | 0.0399 | 0.6731 | — | pass |
| level-negative-wholeScan | TIFF8 displayP3 | 299×245 | 0.0399 | 0.6731 | — | pass |
| level-negative-wholeScan | TIFF16 displayP3 | 299×245 | 0.0244 | 0.0761 | — | pass |
| level-negative-wholeScan | JPEG adobeRGB1998 | 299×245 | 0.0731 | 0.8582 | — | pass |
| level-negative-wholeScan | TIFF8 adobeRGB1998 | 299×245 | 0.0731 | 0.8582 | — | pass |
| level-negative-wholeScan | TIFF16 adobeRGB1998 | 299×245 | 0.0278 | 0.0780 | — | pass |
| level-keystone | preview | 377×251 | 0.0217 | 0.6147 | 0.0464 | pass |
| level-keystone | preview thumb | 240×160 | 0.0343 | 0.6425 | — | pass |
| level-keystone | detail | 219×129 | 0.0142 | 0.3893 | — | pass |
| level-keystone | thumb | 240×160 | 0.0235 | 0.6275 | — | pass |
| level-keystone | JPEG sRGB | 377×251 | 0.0184 | 0.5139 | — | pass |
| level-keystone | TIFF8 sRGB | 377×251 | 0.0184 | 0.5139 | — | pass |
| level-keystone | TIFF16 sRGB | 377×251 | 0.0127 | 0.0690 | — | pass |
| level-keystone | JPEG displayP3 | 377×251 | 0.0217 | 0.6147 | — | pass |
| level-keystone | TIFF8 displayP3 | 377×251 | 0.0217 | 0.6147 | — | pass |
| level-keystone | TIFF16 displayP3 | 377×251 | 0.0133 | 0.0757 | — | pass |
| level-keystone | JPEG adobeRGB1998 | 377×251 | 0.0264 | 0.6350 | — | pass |
| level-keystone | TIFF8 adobeRGB1998 | 377×251 | 0.0264 | 0.6350 | — | pass |
| level-keystone | TIFF16 adobeRGB1998 | 377×251 | 0.0156 | 0.0804 | — | pass |
| level-turned | preview | 217×404 | 0.0149 | 0.4138 | 0.0757 | pass |
| level-turned | preview thumb | 129×240 | 0.0286 | 0.4912 | — | pass |
| level-turned | detail | 127×207 | 0.0121 | 0.3638 | — | pass |
| level-turned | thumb | 129×240 | 0.0149 | 0.4202 | — | pass |
| level-turned | JPEG sRGB | 217×404 | 0.0127 | 0.3678 | — | pass |
| level-turned | TIFF8 sRGB | 217×404 | 0.0127 | 0.3678 | — | pass |
| level-turned | TIFF16 sRGB | 217×404 | 0.0110 | 0.0666 | — | pass |
| level-turned | JPEG displayP3 | 217×404 | 0.0149 | 0.4138 | — | pass |
| level-turned | TIFF8 displayP3 | 217×404 | 0.0149 | 0.4138 | — | pass |
| level-turned | TIFF16 displayP3 | 217×404 | 0.0118 | 0.0782 | — | pass |
| level-turned | JPEG adobeRGB1998 | 217×404 | 0.0202 | 0.4683 | — | pass |
| level-turned | TIFF8 adobeRGB1998 | 217×404 | 0.0202 | 0.4683 | — | pass |
| level-turned | TIFF16 adobeRGB1998 | 217×404 | 0.0144 | 0.0848 | — | pass |
| level-legacy | preview | 442×294 | 0.0118 | 0.4037 | 0.0391 | pass |
| level-legacy | preview thumb | 240×160 | 0.0206 | 0.4976 | — | pass |
| level-legacy | detail | 257×151 | 0.0199 | 0.4705 | — | pass |
| level-legacy | thumb | 240×160 | 0.0114 | 0.3878 | — | pass |
| level-legacy | JPEG sRGB | 442×294 | 0.0106 | 0.3587 | — | pass |
| level-legacy | TIFF8 sRGB | 442×294 | 0.0106 | 0.3587 | — | pass |
| level-legacy | TIFF16 sRGB | 442×294 | 0.0079 | 0.0602 | — | pass |
| level-legacy | JPEG displayP3 | 442×294 | 0.0118 | 0.4037 | — | pass |
| level-legacy | TIFF8 displayP3 | 442×294 | 0.0118 | 0.4037 | — | pass |
| level-legacy | TIFF16 displayP3 | 442×294 | 0.0081 | 0.0621 | — | pass |
| level-legacy | JPEG adobeRGB1998 | 442×294 | 0.0141 | 0.4171 | — | pass |
| level-legacy | TIFF8 adobeRGB1998 | 442×294 | 0.0141 | 0.4171 | — | pass |
| level-legacy | TIFF16 adobeRGB1998 | 442×294 | 0.0091 | 0.0637 | — | pass |
| level-masked-crop | preview | 286×431 | 0.0187 | 0.5292 | 0.6348 | pass |
| level-masked-crop | preview thumb | 160×240 | 0.0289 | 0.5830 | — | pass |
| level-masked-crop | detail | 167×221 | 0.0220 | 0.4340 | — | pass |
| level-masked-crop | thumb | 160×240 | 0.0178 | 0.5294 | — | pass |
| level-masked-crop | JPEG sRGB | 286×431 | 0.0158 | 0.4689 | — | pass |
| level-masked-crop | TIFF8 sRGB | 286×431 | 0.0158 | 0.4689 | — | pass |
| level-masked-crop | TIFF16 sRGB | 286×431 | 0.0121 | 0.0835 | — | pass |
| level-masked-crop | JPEG displayP3 | 286×431 | 0.0187 | 0.5292 | — | pass |
| level-masked-crop | TIFF8 displayP3 | 286×431 | 0.0187 | 0.5292 | — | pass |
| level-masked-crop | TIFF16 displayP3 | 286×431 | 0.0128 | 0.0833 | — | pass |
| level-masked-crop | JPEG adobeRGB1998 | 286×431 | 0.0412 | 0.5652 | — | pass |
| level-masked-crop | TIFF8 adobeRGB1998 | 286×431 | 0.0412 | 0.5652 | — | pass |
| level-masked-crop | TIFF16 adobeRGB1998 | 286×431 | 0.0175 | 0.0829 | — | pass |
| level-crop | preview | 275×100 | 0.0128 | 0.3355 | 0.4346 | pass |
| level-crop | preview thumb | 240×88 | 0.0230 | 0.4000 | — | pass |
| level-crop | detail | 161×51 | 0.0105 | 0.3829 | — | pass |
| level-crop | thumb | 240×88 | 0.0133 | 0.3501 | — | pass |
| level-crop | JPEG sRGB | 275×100 | 0.0097 | 0.3006 | — | pass |
| level-crop | TIFF8 sRGB | 275×100 | 0.0097 | 0.3006 | — | pass |
| level-crop | TIFF16 sRGB | 275×100 | 0.0088 | 0.0411 | — | pass |
| level-crop | JPEG displayP3 | 275×100 | 0.0128 | 0.3355 | — | pass |
| level-crop | TIFF8 displayP3 | 275×100 | 0.0128 | 0.3355 | — | pass |
| level-crop | TIFF16 displayP3 | 275×100 | 0.0098 | 0.0433 | — | pass |
| level-crop | JPEG adobeRGB1998 | 275×100 | 0.0140 | 0.3531 | — | pass |
| level-crop | TIFF8 adobeRGB1998 | 275×100 | 0.0140 | 0.3531 | — | pass |
| level-crop | TIFF16 adobeRGB1998 | 275×100 | 0.0106 | 0.0436 | — | pass |
| level-local | preview | 444×296 | 0.0072 | 0.2852 | 0.0366 | pass |
| level-local | preview thumb | 240×160 | 0.0145 | 0.3966 | — | pass |
| level-local | detail | 258×152 | 0.0112 | 0.3442 | — | pass |
| level-local | thumb | 240×160 | 0.0068 | 0.2687 | — | pass |
| level-local | JPEG sRGB | 444×296 | 0.0063 | 0.2640 | — | pass |
| level-local | TIFF8 sRGB | 444×296 | 0.0063 | 0.2640 | — | pass |
| level-local | TIFF16 sRGB | 444×296 | 0.0053 | 0.0435 | — | pass |
| level-local | JPEG displayP3 | 444×296 | 0.0072 | 0.2852 | — | pass |
| level-local | TIFF8 displayP3 | 444×296 | 0.0072 | 0.2852 | — | pass |
| level-local | TIFF16 displayP3 | 444×296 | 0.0059 | 0.0442 | — | pass |
| level-local | JPEG adobeRGB1998 | 444×296 | 0.0092 | 0.3292 | — | pass |
| level-local | TIFF8 adobeRGB1998 | 444×296 | 0.0092 | 0.3292 | — | pass |
| level-local | TIFF16 adobeRGB1998 | 444×296 | 0.0117 | 0.0477 | — | pass |
| level-component-linear | preview | 274×416 | 0.0170 | 0.5210 | 0.0220 | pass |
| level-component-linear | preview thumb | 159×240 | 0.0268 | 0.5829 | — | pass |
| level-component-linear | detail | 160×213 | 0.0142 | 0.4087 | — | pass |
| level-component-linear | thumb | 159×240 | 0.0178 | 0.5267 | — | pass |
| level-component-linear | JPEG sRGB | 274×416 | 0.0151 | 0.4463 | — | pass |
| level-component-linear | TIFF8 sRGB | 274×416 | 0.0151 | 0.4463 | — | pass |
| level-component-linear | TIFF16 sRGB | 274×416 | 0.0110 | 0.0742 | — | pass |
| level-component-linear | JPEG displayP3 | 274×416 | 0.0170 | 0.5210 | — | pass |
| level-component-linear | TIFF8 displayP3 | 274×416 | 0.0170 | 0.5210 | — | pass |
| level-component-linear | TIFF16 displayP3 | 274×416 | 0.0114 | 0.0824 | — | pass |
| level-component-linear | JPEG adobeRGB1998 | 274×416 | 0.0211 | 0.5354 | — | pass |
| level-component-linear | TIFF8 adobeRGB1998 | 274×416 | 0.0211 | 0.5354 | — | pass |
| level-component-linear | TIFF16 adobeRGB1998 | 274×416 | 0.0147 | 0.0870 | — | pass |
| level-component-luminance | preview | 274×416 | 0.0192 | 0.5390 | 0.0366 | pass |
| level-component-luminance | preview thumb | 159×240 | 0.0335 | 0.6025 | — | pass |
| level-component-luminance | detail | 160×213 | 0.0172 | 0.4204 | — | pass |
| level-component-luminance | thumb | 159×240 | 0.0195 | 0.5559 | — | pass |
| level-component-luminance | JPEG sRGB | 274×416 | 0.0172 | 0.4645 | — | pass |
| level-component-luminance | TIFF8 sRGB | 274×416 | 0.0172 | 0.4645 | — | pass |
| level-component-luminance | TIFF16 sRGB | 274×416 | 0.0124 | 0.0783 | — | pass |
| level-component-luminance | JPEG displayP3 | 274×416 | 0.0192 | 0.5390 | — | pass |
| level-component-luminance | TIFF8 displayP3 | 274×416 | 0.0192 | 0.5390 | — | pass |
| level-component-luminance | TIFF16 displayP3 | 274×416 | 0.0129 | 0.0856 | — | pass |
| level-component-luminance | JPEG adobeRGB1998 | 274×416 | 0.0234 | 0.5650 | — | pass |
| level-component-luminance | TIFF8 adobeRGB1998 | 274×416 | 0.0234 | 0.5650 | — | pass |
| level-component-luminance | TIFF16 adobeRGB1998 | 274×416 | 0.0164 | 0.0890 | — | pass |
| level-component-color | preview | 274×416 | 0.0180 | 0.5803 | 0.0342 | pass |
| level-component-color | preview thumb | 159×240 | 0.0298 | 0.6081 | — | pass |
| level-component-color | detail | 160×213 | 0.0147 | 0.3975 | — | pass |
| level-component-color | thumb | 159×240 | 0.0172 | 0.5566 | — | pass |
| level-component-color | JPEG sRGB | 274×416 | 0.0159 | 0.4657 | — | pass |
| level-component-color | TIFF8 sRGB | 274×416 | 0.0159 | 0.4657 | — | pass |
| level-component-color | TIFF16 sRGB | 274×416 | 0.0110 | 0.0759 | — | pass |
| level-component-color | JPEG displayP3 | 274×416 | 0.0180 | 0.5803 | — | pass |
| level-component-color | TIFF8 displayP3 | 274×416 | 0.0180 | 0.5803 | — | pass |
| level-component-color | TIFF16 displayP3 | 274×416 | 0.0113 | 0.0804 | — | pass |
| level-component-color | JPEG adobeRGB1998 | 274×416 | 0.0212 | 0.5770 | — | pass |
| level-component-color | TIFF8 adobeRGB1998 | 274×416 | 0.0212 | 0.5770 | — | pass |
| level-component-color | TIFF16 adobeRGB1998 | 274×416 | 0.0146 | 0.0854 | — | pass |
| slide-neutral | preview | 480×320 | 0.0011 | 0.0000 | 0.1904 | pass |
| slide-neutral | preview thumb | 240×160 | 0.1697 | 1.0623 | — | pass |
| slide-neutral | detail | 279×164 | 0.0019 | 0.0000 | — | pass |
| slide-neutral | thumb | 240×160 | 0.0015 | 0.0000 | — | pass |
| slide-neutral | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-neutral | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-neutral | TIFF16 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-neutral | JPEG displayP3 | 480×320 | 0.0011 | 0.0000 | — | pass |
| slide-neutral | TIFF8 displayP3 | 480×320 | 0.0011 | 0.0000 | — | pass |
| slide-neutral | TIFF16 displayP3 | 480×320 | 0.0017 | 0.0052 | — | pass |
| slide-neutral | JPEG adobeRGB1998 | 480×320 | 0.0276 | 0.7526 | — | pass |
| slide-neutral | TIFF8 adobeRGB1998 | 480×320 | 0.0276 | 0.7526 | — | pass |
| slide-neutral | TIFF16 adobeRGB1998 | 480×320 | 0.0083 | 0.0142 | — | pass |
| slide-developed | preview | 480×320 | 0.0464 | 0.7048 | 0.5859 | pass |
| slide-developed | preview thumb | 240×160 | 0.1578 | 0.8978 | — | pass |
| slide-developed | detail | 279×164 | 0.0662 | 0.7022 | — | pass |
| slide-developed | thumb | 240×160 | 0.0559 | 0.7745 | — | pass |
| slide-developed | JPEG sRGB | 480×320 | 0.0431 | 0.5978 | — | pass |
| slide-developed | TIFF8 sRGB | 480×320 | 0.0431 | 0.5978 | — | pass |
| slide-developed | TIFF16 sRGB | 480×320 | 0.0406 | 0.1221 | — | pass |
| slide-developed | JPEG displayP3 | 480×320 | 0.0464 | 0.7048 | — | pass |
| slide-developed | TIFF8 displayP3 | 480×320 | 0.0464 | 0.7048 | — | pass |
| slide-developed | TIFF16 displayP3 | 480×320 | 0.0418 | 0.1221 | — | pass |
| slide-developed | JPEG adobeRGB1998 | 480×320 | 0.2125 | 0.7177 | — | pass |
| slide-developed | TIFF8 adobeRGB1998 | 480×320 | 0.2125 | 0.7177 | — | pass |
| slide-developed | TIFF16 adobeRGB1998 | 480×320 | 0.0432 | 0.1267 | — | pass |
| slide-level | preview | 294×294 | 0.0024 | 0.0000 | 0.0488 | pass |
| slide-level | preview thumb | 240×240 | 0.0205 | 0.5253 | — | pass |
| slide-level | detail | 172×151 | 0.0046 | 0.2727 | — | pass |
| slide-level | thumb | 240×240 | 0.0027 | 0.0000 | — | pass |
| slide-level | JPEG sRGB | 294×294 | 0.0000 | 0.0000 | — | pass |
| slide-level | TIFF8 sRGB | 294×294 | 0.0000 | 0.0000 | — | pass |
| slide-level | TIFF16 sRGB | 294×294 | 0.0000 | 0.0009 | — | pass |
| slide-level | JPEG displayP3 | 294×294 | 0.0024 | 0.0000 | — | pass |
| slide-level | TIFF8 displayP3 | 294×294 | 0.0024 | 0.0000 | — | pass |
| slide-level | TIFF16 displayP3 | 294×294 | 0.0025 | 0.0086 | — | pass |
| slide-level | JPEG adobeRGB1998 | 294×294 | 0.0252 | 0.6034 | — | pass |
| slide-level | TIFF8 adobeRGB1998 | 294×294 | 0.0252 | 0.6034 | — | pass |
| slide-level | TIFF16 adobeRGB1998 | 294×294 | 0.0098 | 0.0145 | — | pass |
| slide-mono | preview | 480×320 | 0.0010 | 0.0000 | 0.1782 | pass |
| slide-mono | preview thumb | 240×160 | 0.1864 | 1.0831 | — | pass |
| slide-mono | detail | 279×164 | 0.0016 | 0.0000 | — | pass |
| slide-mono | thumb | 240×160 | 0.0010 | 0.0000 | — | pass |
| slide-mono | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-mono | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-mono | TIFF16 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| slide-mono | JPEG displayP3 | 480×320 | 0.0010 | 0.0000 | — | pass |
| slide-mono | TIFF8 displayP3 | 480×320 | 0.0010 | 0.0000 | — | pass |
| slide-mono | TIFF16 displayP3 | 480×320 | 0.0011 | 0.0062 | — | pass |
| slide-mono | JPEG adobeRGB1998 | 480×320 | 0.0331 | 0.9819 | — | pass |
| slide-mono | TIFF8 adobeRGB1998 | 480×320 | 0.0331 | 0.9819 | — | pass |
| slide-mono | TIFF16 adobeRGB1998 | 480×320 | 0.0070 | 0.0143 | — | pass |
| level-measured-refresh | preview | 440×294 | 0.0092 | 0.3447 | 0.0244 | pass |
| level-measured-refresh | preview thumb | 240×161 | 0.0231 | 0.5115 | — | pass |
| level-measured-refresh | detail | 256×151 | 0.0150 | 0.3904 | — | pass |
| level-measured-refresh | thumb | 240×161 | 0.0115 | 0.3847 | — | pass |
| level-measured-refresh | JPEG sRGB | 440×294 | 0.0078 | 0.3096 | — | pass |
| level-measured-refresh | TIFF8 sRGB | 440×294 | 0.0078 | 0.3096 | — | pass |
| level-measured-refresh | TIFF16 sRGB | 440×294 | 0.0064 | 0.0477 | — | pass |
| level-measured-refresh | JPEG displayP3 | 440×294 | 0.0092 | 0.3447 | — | pass |
| level-measured-refresh | TIFF8 displayP3 | 440×294 | 0.0092 | 0.3447 | — | pass |
| level-measured-refresh | TIFF16 displayP3 | 440×294 | 0.0069 | 0.0485 | — | pass |
| level-measured-refresh | JPEG adobeRGB1998 | 440×294 | 0.0115 | 0.3696 | — | pass |
| level-measured-refresh | TIFF8 adobeRGB1998 | 440×294 | 0.0115 | 0.3696 | — | pass |
| level-measured-refresh | TIFF16 adobeRGB1998 | 440×294 | 0.0125 | 0.0509 | — | pass |
| level-manual-refresh | preview | 440×294 | 0.0100 | 0.3688 | 0.0195 | pass |
| level-manual-refresh | preview thumb | 240×161 | 0.0250 | 0.5115 | — | pass |
| level-manual-refresh | detail | 256×151 | 0.0143 | 0.3813 | — | pass |
| level-manual-refresh | thumb | 240×161 | 0.0125 | 0.4158 | — | pass |
| level-manual-refresh | JPEG sRGB | 440×294 | 0.0087 | 0.3281 | — | pass |
| level-manual-refresh | TIFF8 sRGB | 440×294 | 0.0087 | 0.3281 | — | pass |
| level-manual-refresh | TIFF16 sRGB | 440×294 | 0.0072 | 0.0581 | — | pass |
| level-manual-refresh | JPEG displayP3 | 440×294 | 0.0100 | 0.3688 | — | pass |
| level-manual-refresh | TIFF8 displayP3 | 440×294 | 0.0100 | 0.3688 | — | pass |
| level-manual-refresh | TIFF16 displayP3 | 440×294 | 0.0077 | 0.0606 | — | pass |
| level-manual-refresh | JPEG adobeRGB1998 | 440×294 | 0.0128 | 0.3984 | — | pass |
| level-manual-refresh | TIFF8 adobeRGB1998 | 440×294 | 0.0128 | 0.3984 | — | pass |
| level-manual-refresh | TIFF16 adobeRGB1998 | 440×294 | 0.0136 | 0.0661 | — | pass |
| manual-aperture-refresh | preview | 480×320 | 0.0084 | 0.3386 | 0.1440 | pass |
| manual-aperture-refresh | preview thumb | 240×160 | 0.0794 | 0.8147 | — | pass |
| manual-aperture-refresh | detail | 279×164 | 0.0163 | 0.3995 | — | pass |
| manual-aperture-refresh | thumb | 240×160 | 0.0083 | 0.3511 | — | pass |
| manual-aperture-refresh | JPEG sRGB | 480×320 | 0.0063 | 0.2807 | — | pass |
| manual-aperture-refresh | TIFF8 sRGB | 480×320 | 0.0063 | 0.2807 | — | pass |
| manual-aperture-refresh | TIFF16 sRGB | 480×320 | 0.0058 | 0.0530 | — | pass |
| manual-aperture-refresh | JPEG displayP3 | 480×320 | 0.0084 | 0.3386 | — | pass |
| manual-aperture-refresh | TIFF8 displayP3 | 480×320 | 0.0084 | 0.3386 | — | pass |
| manual-aperture-refresh | TIFF16 displayP3 | 480×320 | 0.0064 | 0.0552 | — | pass |
| manual-aperture-refresh | JPEG adobeRGB1998 | 480×320 | 0.0110 | 0.3884 | — | pass |
| manual-aperture-refresh | TIFF8 adobeRGB1998 | 480×320 | 0.0110 | 0.3884 | — | pass |
| manual-aperture-refresh | TIFF16 adobeRGB1998 | 480×320 | 0.0128 | 0.0588 | — | pass |
| virtual-roll | preview | 327×212 | 0.0066 | 0.2934 | 0.0928 | pass |
| virtual-roll | preview thumb | 240×156 | 0.0108 | 0.3485 | — | pass |
| virtual-roll | detail | 191×109 | 0.0096 | 0.3155 | — | pass |
| virtual-roll | thumb | 240×156 | 0.0207 | 0.3924 | — | pass |
| virtual-roll | JPEG sRGB | 327×212 | 0.0054 | 0.2548 | — | pass |
| virtual-roll | TIFF8 sRGB | 327×212 | 0.0054 | 0.2548 | — | pass |
| virtual-roll | TIFF16 sRGB | 327×212 | 0.0049 | 0.0378 | — | pass |
| virtual-roll | JPEG displayP3 | 327×212 | 0.0066 | 0.2934 | — | pass |
| virtual-roll | TIFF8 displayP3 | 327×212 | 0.0066 | 0.2934 | — | pass |
| virtual-roll | TIFF16 displayP3 | 327×212 | 0.0052 | 0.0378 | — | pass |
| virtual-roll | JPEG adobeRGB1998 | 327×212 | 0.0086 | 0.3442 | — | pass |
| virtual-roll | TIFF8 adobeRGB1998 | 327×212 | 0.0086 | 0.3442 | — | pass |
| virtual-roll | TIFF16 adobeRGB1998 | 327×212 | 0.0120 | 0.0429 | — | pass |
| 24MP | preview | 1600×1067 | 0.0263 | 0.5012 | 0.6250 | pass |
| 24MP | preview thumb | 240×161 | 0.0339 | 0.5199 | — | pass |
| 24MP | detail | 2560×1440 | 0.0365 | 0.6080 | — | pass |
| 24MP | fractional detail | 2561×1440 | 0.0439 | 0.7045 | — | pass |
| 24MP | thumb | 240×160 | 0.0149 | 0.4149 | — | pass |
