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
| sweep-density-edge | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| sweep-density-edge | preview thumb | 240×160 | 0.1224 | 1.0656 | — | pass |
| sweep-density-edge | detail | 279×164 | 0.0194 | 0.4274 | — | pass |
| sweep-density-edge | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| sweep-density-edge | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| sweep-density-edge | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| sweep-density-edge | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| sweep-density-edge | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| sweep-density-edge | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| sweep-density-edge | TIFF16 displayP3 | 480×320 | 0.0106 | 0.0719 | — | pass |
| sweep-density-edge | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| sweep-density-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| sweep-density-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0156 | 0.0769 | — | pass |
| sweep-density-edge | Lanczos | 320×213 | 0.0229 | 0.0653 | — | pass |
| sweep-density-edge | sharpen screen | 320×213 | 0.0330 | 0.0886 | — | pass |
| sweep-density-edge | sharpen glossy | 480×320 | 0.0159 | 0.0718 | — | pass |
| sweep-density-edge | sharpen matte | 480×320 | 0.0171 | 0.0815 | — | pass |
| sweep-density-edge | sheet border | 531×397 | 0.0143 | 0.4722 | — | pass |
| sweep-density-edge | sheet portrait | 512×640 | 0.0110 | 0.0806 | — | pass |
| sweep-density-edge | sheet square | 500×500 | 0.0175 | 0.5418 | — | pass |
| sweep-density-edge | sheet instant | 420×344 | 0.0164 | 0.1109 | — | pass |
| sweep-density-charcoal-edge | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| sweep-density-charcoal-edge | preview thumb | 240×160 | 0.1156 | 0.9612 | — | pass |
| sweep-density-charcoal-edge | detail | 279×164 | 0.0194 | 0.4274 | — | pass |
| sweep-density-charcoal-edge | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| sweep-density-charcoal-edge | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| sweep-density-charcoal-edge | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| sweep-density-charcoal-edge | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| sweep-density-charcoal-edge | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| sweep-density-charcoal-edge | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| sweep-density-charcoal-edge | TIFF16 displayP3 | 480×320 | 0.0105 | 0.0719 | — | pass |
| sweep-density-charcoal-edge | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| sweep-density-charcoal-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| sweep-density-charcoal-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0149 | 0.0769 | — | pass |
| sweep-legacy-edge | preview | 480×320 | 0.0153 | 0.4984 | 0.1196 | pass |
| sweep-legacy-edge | preview thumb | 240×160 | 0.0997 | 0.8934 | — | pass |
| sweep-legacy-edge | detail | 279×164 | 0.0236 | 0.5145 | — | pass |
| sweep-legacy-edge | thumb | 240×160 | 0.0155 | 0.4995 | — | pass |
| sweep-legacy-edge | JPEG sRGB | 480×320 | 0.0139 | 0.4414 | — | pass |
| sweep-legacy-edge | TIFF8 sRGB | 480×320 | 0.0139 | 0.4414 | — | pass |
| sweep-legacy-edge | TIFF16 sRGB | 480×320 | 0.0098 | 0.0802 | — | pass |
| sweep-legacy-edge | JPEG displayP3 | 480×320 | 0.0153 | 0.4984 | — | pass |
| sweep-legacy-edge | TIFF8 displayP3 | 480×320 | 0.0153 | 0.4984 | — | pass |
| sweep-legacy-edge | TIFF16 displayP3 | 480×320 | 0.0100 | 0.0842 | — | pass |
| sweep-legacy-edge | JPEG adobeRGB1998 | 480×320 | 0.0174 | 0.5151 | — | pass |
| sweep-legacy-edge | TIFF8 adobeRGB1998 | 480×320 | 0.0174 | 0.5151 | — | pass |
| sweep-legacy-edge | TIFF16 adobeRGB1998 | 480×320 | 0.0112 | 0.0866 | — | pass |
| sweep-creative | preview | 480×320 | 0.0308 | 0.6126 | 0.1245 | pass |
| sweep-creative | preview thumb | 240×160 | 0.1250 | 0.9599 | — | pass |
| sweep-creative | detail | 279×164 | 0.0414 | 0.5759 | — | pass |
| sweep-creative | thumb | 240×160 | 0.0337 | 0.7221 | — | pass |
| sweep-creative | JPEG sRGB | 480×320 | 0.0304 | 0.5681 | — | pass |
| sweep-creative | TIFF8 sRGB | 480×320 | 0.0304 | 0.5681 | — | pass |
| sweep-creative | TIFF16 sRGB | 480×320 | 0.0222 | 0.1561 | — | pass |
| sweep-creative | JPEG displayP3 | 480×320 | 0.0308 | 0.6126 | — | pass |
| sweep-creative | TIFF8 displayP3 | 480×320 | 0.0308 | 0.6126 | — | pass |
| sweep-creative | TIFF16 displayP3 | 480×320 | 0.0224 | 0.1555 | — | pass |
| sweep-creative | JPEG adobeRGB1998 | 480×320 | 0.0301 | 0.6337 | — | pass |
| sweep-creative | TIFF8 adobeRGB1998 | 480×320 | 0.0301 | 0.6337 | — | pass |
| sweep-creative | TIFF16 adobeRGB1998 | 480×320 | 0.0262 | 0.1560 | — | pass |
| sweep-legacy-creative | preview | 480×320 | 0.0263 | 0.6020 | 0.2759 | pass |
| sweep-legacy-creative | preview thumb | 240×160 | 0.0973 | 0.9304 | — | pass |
| sweep-legacy-creative | detail | 279×164 | 0.0412 | 0.8184 | — | pass |
| sweep-legacy-creative | thumb | 240×160 | 0.0293 | 0.7952 | — | pass |
| sweep-legacy-creative | JPEG sRGB | 480×320 | 0.0279 | 0.5673 | — | pass |
| sweep-legacy-creative | TIFF8 sRGB | 480×320 | 0.0279 | 0.5673 | — | pass |
| sweep-legacy-creative | TIFF16 sRGB | 480×320 | 0.0224 | 0.1577 | — | pass |
| sweep-legacy-creative | JPEG displayP3 | 480×320 | 0.0263 | 0.6020 | — | pass |
| sweep-legacy-creative | TIFF8 displayP3 | 480×320 | 0.0263 | 0.6020 | — | pass |
| sweep-legacy-creative | TIFF16 displayP3 | 480×320 | 0.0225 | 0.1576 | — | pass |
| sweep-legacy-creative | JPEG adobeRGB1998 | 480×320 | 0.0276 | 0.6603 | — | pass |
| sweep-legacy-creative | TIFF8 adobeRGB1998 | 480×320 | 0.0276 | 0.6603 | — | pass |
| sweep-legacy-creative | TIFF16 adobeRGB1998 | 480×320 | 0.0224 | 0.1562 | — | pass |
| sweep-linear-local | preview | 480×320 | 0.0166 | 0.5672 | 0.0977 | pass |
| sweep-linear-local | preview thumb | 240×160 | 0.1024 | 1.0656 | — | pass |
| sweep-linear-local | detail | 279×164 | 0.0174 | 0.4047 | — | pass |
| sweep-linear-local | thumb | 240×160 | 0.0164 | 0.5416 | — | pass |
| sweep-linear-local | JPEG sRGB | 480×320 | 0.0132 | 0.4697 | — | pass |
| sweep-linear-local | TIFF8 sRGB | 480×320 | 0.0132 | 0.4697 | — | pass |
| sweep-linear-local | TIFF16 sRGB | 480×320 | 0.0088 | 0.0684 | — | pass |
| sweep-linear-local | JPEG displayP3 | 480×320 | 0.0166 | 0.5672 | — | pass |
| sweep-linear-local | TIFF8 displayP3 | 480×320 | 0.0166 | 0.5672 | — | pass |
| sweep-linear-local | TIFF16 displayP3 | 480×320 | 0.0102 | 0.0728 | — | pass |
| sweep-linear-local | JPEG adobeRGB1998 | 480×320 | 0.0198 | 0.5561 | — | pass |
| sweep-linear-local | TIFF8 adobeRGB1998 | 480×320 | 0.0198 | 0.5561 | — | pass |
| sweep-linear-local | TIFF16 adobeRGB1998 | 480×320 | 0.0154 | 0.0782 | — | pass |
| sweep-flat-field | preview | 480×320 | 0.0251 | 0.4978 | 0.1440 | pass |
| sweep-flat-field | preview thumb | 240×160 | 0.1042 | 0.6913 | — | pass |
| sweep-flat-field | detail | 279×164 | 0.0277 | 0.4550 | — | pass |
| sweep-flat-field | thumb | 240×160 | 0.0217 | 0.4751 | — | pass |
| sweep-flat-field | JPEG sRGB | 480×320 | 0.0217 | 0.4595 | — | pass |
| sweep-flat-field | TIFF8 sRGB | 480×320 | 0.0217 | 0.4595 | — | pass |
| sweep-flat-field | TIFF16 sRGB | 480×320 | 0.0173 | 0.1500 | — | pass |
| sweep-flat-field | JPEG displayP3 | 480×320 | 0.0251 | 0.4978 | — | pass |
| sweep-flat-field | TIFF8 displayP3 | 480×320 | 0.0251 | 0.4978 | — | pass |
| sweep-flat-field | TIFF16 displayP3 | 480×320 | 0.0183 | 0.1628 | — | pass |
| sweep-flat-field | JPEG adobeRGB1998 | 480×320 | 0.0298 | 0.5263 | — | pass |
| sweep-flat-field | TIFF8 adobeRGB1998 | 480×320 | 0.0298 | 0.5263 | — | pass |
| sweep-flat-field | TIFF16 adobeRGB1998 | 480×320 | 0.0233 | 0.1620 | — | pass |
| heal-far | preview | 480×320 | 0.0177 | 0.5327 | 0.1709 | pass |
| heal-far | preview thumb | 240×160 | 0.1228 | 1.0656 | — | pass |
| heal-far | detail | 279×164 | 0.0220 | 0.4417 | — | pass |
| heal-far | thumb | 240×160 | 0.0194 | 0.5745 | — | pass |
| heal-far | JPEG sRGB | 480×320 | 0.0143 | 0.4916 | — | pass |
| heal-far | TIFF8 sRGB | 480×320 | 0.0143 | 0.4916 | — | pass |
| heal-far | TIFF16 sRGB | 480×320 | 0.0098 | 0.0679 | — | pass |
| heal-far | JPEG displayP3 | 480×320 | 0.0177 | 0.5327 | — | pass |
| heal-far | TIFF8 displayP3 | 480×320 | 0.0177 | 0.5327 | — | pass |
| heal-far | TIFF16 displayP3 | 480×320 | 0.0116 | 0.0725 | — | pass |
| heal-far | JPEG adobeRGB1998 | 480×320 | 0.0216 | 0.5827 | — | pass |
| heal-far | TIFF8 adobeRGB1998 | 480×320 | 0.0216 | 0.5827 | — | pass |
| heal-far | TIFF16 adobeRGB1998 | 480×320 | 0.0169 | 0.0785 | — | pass |
| heal-diagonal | preview | 480×320 | 0.0152 | 0.4169 | 0.1465 | pass |
| heal-diagonal | preview thumb | 240×160 | 0.1027 | 0.7067 | — | pass |
| heal-diagonal | detail | 279×164 | 0.0197 | 0.4079 | — | pass |
| heal-diagonal | thumb | 240×160 | 0.0165 | 0.4123 | — | pass |
| heal-diagonal | JPEG sRGB | 480×320 | 0.0133 | 0.3875 | — | pass |
| heal-diagonal | TIFF8 sRGB | 480×320 | 0.0133 | 0.3875 | — | pass |
| heal-diagonal | TIFF16 sRGB | 480×320 | 0.0108 | 0.0768 | — | pass |
| heal-diagonal | JPEG displayP3 | 480×320 | 0.0152 | 0.4169 | — | pass |
| heal-diagonal | TIFF8 displayP3 | 480×320 | 0.0152 | 0.4169 | — | pass |
| heal-diagonal | TIFF16 displayP3 | 480×320 | 0.0120 | 0.0877 | — | pass |
| heal-diagonal | JPEG adobeRGB1998 | 480×320 | 0.0187 | 0.4383 | — | pass |
| heal-diagonal | TIFF8 adobeRGB1998 | 480×320 | 0.0187 | 0.4383 | — | pass |
| heal-diagonal | TIFF16 adobeRGB1998 | 480×320 | 0.0162 | 0.0878 | — | pass |
| heal-overlap | preview | 480×320 | 0.0182 | 0.5427 | 0.1709 | pass |
| heal-overlap | preview thumb | 240×160 | 0.1232 | 1.0656 | — | pass |
| heal-overlap | detail | 279×164 | 0.0220 | 0.4417 | — | pass |
| heal-overlap | thumb | 240×160 | 0.0197 | 0.5745 | — | pass |
| heal-overlap | JPEG sRGB | 480×320 | 0.0147 | 0.4963 | — | pass |
| heal-overlap | TIFF8 sRGB | 480×320 | 0.0147 | 0.4963 | — | pass |
| heal-overlap | TIFF16 sRGB | 480×320 | 0.0099 | 0.0687 | — | pass |
| heal-overlap | JPEG displayP3 | 480×320 | 0.0182 | 0.5427 | — | pass |
| heal-overlap | TIFF8 displayP3 | 480×320 | 0.0182 | 0.5427 | — | pass |
| heal-overlap | TIFF16 displayP3 | 480×320 | 0.0117 | 0.0726 | — | pass |
| heal-overlap | JPEG adobeRGB1998 | 480×320 | 0.0221 | 0.5916 | — | pass |
| heal-overlap | TIFF8 adobeRGB1998 | 480×320 | 0.0221 | 0.5916 | — | pass |
| heal-overlap | TIFF16 adobeRGB1998 | 480×320 | 0.0171 | 0.0789 | — | pass |
| heal-edges | preview | 480×320 | 0.0279 | 0.6181 | 0.5688 | pass |
| heal-edges | preview thumb | 240×160 | 0.1629 | 1.0016 | — | pass |
| heal-edges | detail | 279×164 | 0.0388 | 0.6869 | — | pass |
| heal-edges | thumb | 240×160 | 0.0270 | 0.6104 | — | pass |
| heal-edges | JPEG sRGB | 480×320 | 0.0226 | 0.5243 | — | pass |
| heal-edges | TIFF8 sRGB | 480×320 | 0.0226 | 0.5243 | — | pass |
| heal-edges | TIFF16 sRGB | 480×320 | 0.0223 | 0.0704 | — | pass |
| heal-edges | JPEG displayP3 | 480×320 | 0.0279 | 0.6181 | — | pass |
| heal-edges | TIFF8 displayP3 | 480×320 | 0.0279 | 0.6181 | — | pass |
| heal-edges | TIFF16 displayP3 | 480×320 | 0.0235 | 0.0719 | — | pass |
| heal-edges | JPEG adobeRGB1998 | 480×320 | 0.0365 | 0.7502 | — | pass |
| heal-edges | TIFF8 adobeRGB1998 | 480×320 | 0.0365 | 0.7502 | — | pass |
| heal-edges | TIFF16 adobeRGB1998 | 480×320 | 0.0222 | 0.0744 | — | pass |
| heal-224 | preview | 480×320 | 0.0178 | 0.5327 | 0.1709 | pass |
| heal-224 | preview thumb | 240×160 | 0.1223 | 1.0410 | — | pass |
| heal-224 | detail | 279×164 | 0.0221 | 0.4438 | — | pass |
| heal-224 | thumb | 240×160 | 0.0195 | 0.5817 | — | pass |
| heal-224 | JPEG sRGB | 480×320 | 0.0144 | 0.4909 | — | pass |
| heal-224 | TIFF8 sRGB | 480×320 | 0.0144 | 0.4909 | — | pass |
| heal-224 | TIFF16 sRGB | 480×320 | 0.0099 | 0.0687 | — | pass |
| heal-224 | JPEG displayP3 | 480×320 | 0.0178 | 0.5327 | — | pass |
| heal-224 | TIFF8 displayP3 | 480×320 | 0.0178 | 0.5327 | — | pass |
| heal-224 | TIFF16 displayP3 | 480×320 | 0.0117 | 0.0732 | — | pass |
| heal-224 | JPEG adobeRGB1998 | 480×320 | 0.0218 | 0.5837 | — | pass |
| heal-224 | TIFF8 adobeRGB1998 | 480×320 | 0.0218 | 0.5837 | — | pass |
| heal-224 | TIFF16 adobeRGB1998 | 480×320 | 0.0170 | 0.0795 | — | pass |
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
| ektar-density | preview | 900×586 | 0.0308 | 0.5621 | 0.0293 | pass |
| ektar-density | preview thumb | 240×157 | 0.0486 | 0.6741 | — | pass |
| ektar-density | detail | 557×319 | 0.0285 | 0.4979 | — | pass |
| ektar-density | thumb | 240×157 | 0.0359 | 0.5946 | — | pass |
| ektar-density | JPEG sRGB | 960×625 | 0.0226 | 0.4467 | — | pass |
| ektar-density | TIFF8 sRGB | 960×625 | 0.0226 | 0.4467 | — | pass |
| ektar-density | TIFF16 sRGB | 960×625 | 0.0164 | 0.0665 | — | pass |
| ektar-density | JPEG displayP3 | 960×625 | 0.0254 | 0.5082 | — | pass |
| ektar-density | TIFF8 displayP3 | 960×625 | 0.0254 | 0.5082 | — | pass |
| ektar-density | TIFF16 displayP3 | 960×625 | 0.0169 | 0.0679 | — | pass |
| ektar-density | JPEG adobeRGB1998 | 960×625 | 0.0323 | 0.5521 | — | pass |
| ektar-density | TIFF8 adobeRGB1998 | 960×625 | 0.0323 | 0.5521 | — | pass |
| ektar-density | TIFF16 adobeRGB1998 | 960×625 | 0.0207 | 0.0705 | — | pass |
| ektar-legacy | preview | 900×586 | 0.0328 | 0.6367 | 0.0317 | pass |
| ektar-legacy | preview thumb | 240×157 | 0.0562 | 0.8281 | — | pass |
| ektar-legacy | detail | 557×319 | 0.0393 | 0.6497 | — | pass |
| ektar-legacy | thumb | 240×157 | 0.0414 | 0.7473 | — | pass |
| ektar-legacy | JPEG sRGB | 960×625 | 0.0271 | 0.5229 | — | pass |
| ektar-legacy | TIFF8 sRGB | 960×625 | 0.0271 | 0.5229 | — | pass |
| ektar-legacy | TIFF16 sRGB | 960×625 | 0.0201 | 0.1038 | — | pass |
| ektar-legacy | JPEG displayP3 | 960×625 | 0.0296 | 0.5894 | — | pass |
| ektar-legacy | TIFF8 displayP3 | 960×625 | 0.0296 | 0.5894 | — | pass |
| ektar-legacy | TIFF16 displayP3 | 960×625 | 0.0205 | 0.1106 | — | pass |
| ektar-legacy | JPEG adobeRGB1998 | 960×625 | 0.0363 | 0.6362 | — | pass |
| ektar-legacy | TIFF8 adobeRGB1998 | 960×625 | 0.0363 | 0.6362 | — | pass |
| ektar-legacy | TIFF16 adobeRGB1998 | 960×625 | 0.0222 | 0.1128 | — | pass |
| ektar-creative | preview | 900×586 | 0.0536 | 0.7184 | 0.0342 | pass |
| ektar-creative | preview thumb | 240×157 | 0.0654 | 0.7939 | — | pass |
| ektar-creative | detail | 557×319 | 0.0516 | 0.6317 | — | pass |
| ektar-creative | thumb | 240×157 | 0.0630 | 0.9254 | — | pass |
| ektar-creative | JPEG sRGB | 960×625 | 0.0499 | 0.5834 | — | pass |
| ektar-creative | TIFF8 sRGB | 960×625 | 0.0499 | 0.5834 | — | pass |
| ektar-creative | TIFF16 sRGB | 960×625 | 0.0362 | 0.2018 | — | pass |
| ektar-creative | JPEG displayP3 | 960×625 | 0.0506 | 0.6523 | — | pass |
| ektar-creative | TIFF8 displayP3 | 960×625 | 0.0506 | 0.6523 | — | pass |
| ektar-creative | TIFF16 displayP3 | 960×625 | 0.0364 | 0.2016 | — | pass |
| ektar-creative | JPEG adobeRGB1998 | 960×625 | 0.0565 | 0.7108 | — | pass |
| ektar-creative | TIFF8 adobeRGB1998 | 960×625 | 0.0565 | 0.7108 | — | pass |
| ektar-creative | TIFF16 adobeRGB1998 | 960×625 | 0.0387 | 0.2036 | — | pass |
| ektar-heal | preview | 900×586 | 0.2136 | 1.0092 | 0.0659 | pass |
| ektar-heal | preview thumb | 240×157 | 0.1367 | 0.9330 | — | pass |
| ektar-heal | detail | 557×319 | 0.0290 | 0.5014 | — | pass |
| ektar-heal | thumb | 240×157 | 0.1777 | 0.9026 | — | pass |
| ektar-heal | JPEG sRGB | 960×625 | 0.0241 | 0.4582 | — | pass |
| ektar-heal | TIFF8 sRGB | 960×625 | 0.0241 | 0.4582 | — | pass |
| ektar-heal | TIFF16 sRGB | 960×625 | 0.0176 | 0.0764 | — | pass |
| ektar-heal | JPEG displayP3 | 960×625 | 0.0264 | 0.5152 | — | pass |
| ektar-heal | TIFF8 displayP3 | 960×625 | 0.0264 | 0.5152 | — | pass |
| ektar-heal | TIFF16 displayP3 | 960×625 | 0.0181 | 0.0796 | — | pass |
| ektar-heal | JPEG adobeRGB1998 | 960×625 | 0.0333 | 0.5585 | — | pass |
| ektar-heal | TIFF8 adobeRGB1998 | 960×625 | 0.0333 | 0.5585 | — | pass |
| ektar-heal | TIFF16 adobeRGB1998 | 960×625 | 0.0218 | 0.0822 | — | pass |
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
| film-edge-upright | preview | 404×236 | 0.0284 | 0.6251 | 0.1196 | pass |
| film-edge-upright | preview thumb | 240×141 | 0.0433 | 0.6396 | — | pass |
| film-edge-upright | detail | 235×121 | 0.0159 | 0.3988 | — | pass |
| film-edge-upright | thumb | 240×160 | 0.0313 | 0.5974 | — | pass |
| film-edge-upright | JPEG sRGB | 481×321 | 0.0139 | 0.4677 | — | pass |
| film-edge-upright | TIFF8 sRGB | 481×321 | 0.0139 | 0.4677 | — | pass |
| film-edge-upright | TIFF16 sRGB | 481×321 | 0.0093 | 0.0675 | — | pass |
| film-edge-upright | JPEG displayP3 | 481×321 | 0.0175 | 0.5784 | — | pass |
| film-edge-upright | TIFF8 displayP3 | 481×321 | 0.0175 | 0.5784 | — | pass |
| film-edge-upright | TIFF16 displayP3 | 481×321 | 0.0104 | 0.0719 | — | pass |
| film-edge-upright | JPEG adobeRGB1998 | 481×321 | 0.0201 | 0.5629 | — | pass |
| film-edge-upright | TIFF8 adobeRGB1998 | 481×321 | 0.0201 | 0.5629 | — | pass |
| film-edge-upright | TIFF16 adobeRGB1998 | 481×321 | 0.0162 | 0.0769 | — | pass |
| film-edge-upright | Lanczos | 320×214 | 0.0137 | 0.0759 | — | pass |
| film-edge-upright | sharpen | 481×321 | 0.0108 | 0.0759 | — | pass |
| film-edge-upright | sheet | 400×500 | 0.0061 | 0.0648 | — | pass |
| film-edge-quarter | preview | 236×404 | 0.0284 | 0.6251 | 0.2100 | pass |
| film-edge-quarter | preview thumb | 141×240 | 0.0433 | 0.6396 | — | pass |
| film-edge-quarter | detail | 137×207 | 0.0159 | 0.3822 | — | pass |
| film-edge-quarter | thumb | 160×240 | 0.0301 | 0.6020 | — | pass |
| film-edge-quarter | JPEG sRGB | 321×481 | 0.0139 | 0.4677 | — | pass |
| film-edge-quarter | TIFF8 sRGB | 321×481 | 0.0139 | 0.4677 | — | pass |
| film-edge-quarter | TIFF16 sRGB | 321×481 | 0.0093 | 0.0675 | — | pass |
| film-edge-quarter | JPEG displayP3 | 321×481 | 0.0175 | 0.5784 | — | pass |
| film-edge-quarter | TIFF8 displayP3 | 321×481 | 0.0175 | 0.5784 | — | pass |
| film-edge-quarter | TIFF16 displayP3 | 321×481 | 0.0104 | 0.0719 | — | pass |
| film-edge-quarter | JPEG adobeRGB1998 | 321×481 | 0.0201 | 0.5629 | — | pass |
| film-edge-quarter | TIFF8 adobeRGB1998 | 321×481 | 0.0201 | 0.5629 | — | pass |
| film-edge-quarter | TIFF16 adobeRGB1998 | 321×481 | 0.0162 | 0.0769 | — | pass |
| film-edge-quarter | Lanczos | 214×320 | 0.0137 | 0.0748 | — | pass |
| film-edge-quarter | sharpen | 321×481 | 0.0108 | 0.0757 | — | pass |
| film-edge-quarter | sheet | 400×500 | 0.0089 | 0.0730 | — | pass |
| film-edge-mirror | preview | 404×236 | 0.0284 | 0.6251 | 0.1196 | pass |
| film-edge-mirror | preview thumb | 240×141 | 0.0433 | 0.6396 | — | pass |
| film-edge-mirror | detail | 235×121 | 0.0159 | 0.4001 | — | pass |
| film-edge-mirror | thumb | 240×160 | 0.0301 | 0.6020 | — | pass |
| film-edge-mirror | JPEG sRGB | 481×321 | 0.0139 | 0.4677 | — | pass |
| film-edge-mirror | TIFF8 sRGB | 481×321 | 0.0139 | 0.4677 | — | pass |
| film-edge-mirror | TIFF16 sRGB | 481×321 | 0.0093 | 0.0675 | — | pass |
| film-edge-mirror | JPEG displayP3 | 481×321 | 0.0175 | 0.5784 | — | pass |
| film-edge-mirror | TIFF8 displayP3 | 481×321 | 0.0175 | 0.5784 | — | pass |
| film-edge-mirror | TIFF16 displayP3 | 481×321 | 0.0104 | 0.0719 | — | pass |
| film-edge-mirror | JPEG adobeRGB1998 | 481×321 | 0.0201 | 0.5629 | — | pass |
| film-edge-mirror | TIFF8 adobeRGB1998 | 481×321 | 0.0201 | 0.5629 | — | pass |
| film-edge-mirror | TIFF16 adobeRGB1998 | 481×321 | 0.0162 | 0.0769 | — | pass |
| film-edge-mirror | Lanczos | 320×214 | 0.0137 | 0.0749 | — | pass |
| film-edge-mirror | sharpen | 481×321 | 0.0108 | 0.0759 | — | pass |
| film-edge-mirror | sheet | 400×500 | 0.0061 | 0.0650 | — | pass |
| custom-domain | preview | 480×320 | 0.0278 | 0.5845 | 0.1758 | pass |
| custom-domain | preview thumb | 240×160 | 0.1198 | 0.9862 | — | pass |
| custom-domain | detail | 279×164 | 0.0319 | 0.6089 | — | pass |
| custom-domain | thumb | 240×160 | 0.0340 | 0.7043 | — | pass |
| custom-domain | JPEG sRGB | 480×320 | 0.0262 | 0.5072 | — | pass |
| custom-domain | TIFF8 sRGB | 480×320 | 0.0262 | 0.5072 | — | pass |
| custom-domain | TIFF16 sRGB | 480×320 | 0.0213 | 0.1747 | — | pass |
| custom-domain | JPEG displayP3 | 480×320 | 0.0278 | 0.5845 | — | pass |
| custom-domain | TIFF8 displayP3 | 480×320 | 0.0278 | 0.5845 | — | pass |
| custom-domain | TIFF16 displayP3 | 480×320 | 0.0216 | 0.1755 | — | pass |
| custom-domain | JPEG adobeRGB1998 | 480×320 | 0.0372 | 0.6376 | — | pass |
| custom-domain | TIFF8 adobeRGB1998 | 480×320 | 0.0372 | 0.6376 | — | pass |
| custom-domain | TIFF16 adobeRGB1998 | 480×320 | 0.0259 | 0.1767 | — | pass |
| JNL 自然暖调 | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| JNL 自然暖调 | preview thumb | 240×160 | 0.1224 | 1.0656 | — | pass |
| JNL 自然暖调 | detail | 279×164 | 0.0194 | 0.4274 | — | pass |
| JNL 自然暖调 | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| JNL 自然暖调 | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| JNL 自然暖调 | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| JNL 自然暖调 | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| JNL 自然暖调 | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| JNL 自然暖调 | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| JNL 自然暖调 | TIFF16 displayP3 | 480×320 | 0.0106 | 0.0719 | — | pass |
| JNL 自然暖调 | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| JNL 自然暖调 | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| JNL 自然暖调 | TIFF16 adobeRGB1998 | 480×320 | 0.0156 | 0.0769 | — | pass |
| 清透日光 | preview | 480×320 | 0.0182 | 0.4364 | 0.2905 | pass |
| 清透日光 | preview thumb | 240×160 | 0.1174 | 0.8750 | — | pass |
| 清透日光 | detail | 279×164 | 0.0287 | 0.4945 | — | pass |
| 清透日光 | thumb | 240×160 | 0.0180 | 0.4539 | — | pass |
| 清透日光 | JPEG sRGB | 480×320 | 0.0132 | 0.3885 | — | pass |
| 清透日光 | TIFF8 sRGB | 480×320 | 0.0132 | 0.3885 | — | pass |
| 清透日光 | TIFF16 sRGB | 480×320 | 0.0106 | 0.0594 | — | pass |
| 清透日光 | JPEG displayP3 | 480×320 | 0.0182 | 0.4364 | — | pass |
| 清透日光 | TIFF8 displayP3 | 480×320 | 0.0182 | 0.4364 | — | pass |
| 清透日光 | TIFF16 displayP3 | 480×320 | 0.0128 | 0.0647 | — | pass |
| 清透日光 | JPEG adobeRGB1998 | 480×320 | 0.0144 | 0.4067 | — | pass |
| 清透日光 | TIFF8 adobeRGB1998 | 480×320 | 0.0144 | 0.4067 | — | pass |
| 清透日光 | TIFF16 adobeRGB1998 | 480×320 | 0.0145 | 0.0627 | — | pass |
| 柔和人像 | preview | 480×320 | 0.0447 | 0.6853 | 0.1489 | pass |
| 柔和人像 | preview thumb | 240×160 | 0.1467 | 1.0667 | — | pass |
| 柔和人像 | detail | 279×164 | 0.0347 | 0.6111 | — | pass |
| 柔和人像 | thumb | 240×160 | 0.0452 | 0.6918 | — | pass |
| 柔和人像 | JPEG sRGB | 480×320 | 0.0378 | 0.6085 | — | pass |
| 柔和人像 | TIFF8 sRGB | 480×320 | 0.0378 | 0.6085 | — | pass |
| 柔和人像 | TIFF16 sRGB | 480×320 | 0.0207 | 0.1580 | — | pass |
| 柔和人像 | JPEG displayP3 | 480×320 | 0.0447 | 0.6853 | — | pass |
| 柔和人像 | TIFF8 displayP3 | 480×320 | 0.0447 | 0.6853 | — | pass |
| 柔和人像 | TIFF16 displayP3 | 480×320 | 0.0213 | 0.1585 | — | pass |
| 柔和人像 | JPEG adobeRGB1998 | 480×320 | 0.0378 | 0.6648 | — | pass |
| 柔和人像 | TIFF8 adobeRGB1998 | 480×320 | 0.0378 | 0.6648 | — | pass |
| 柔和人像 | TIFF16 adobeRGB1998 | 480×320 | 0.0238 | 0.1539 | — | pass |
| 高对比街拍 | preview | 480×320 | 0.0118 | 0.4120 | 0.3149 | pass |
| 高对比街拍 | preview thumb | 240×160 | 0.1079 | 0.9274 | — | pass |
| 高对比街拍 | detail | 279×164 | 0.0159 | 0.4075 | — | pass |
| 高对比街拍 | thumb | 240×160 | 0.0110 | 0.3747 | — | pass |
| 高对比街拍 | JPEG sRGB | 480×320 | 0.0086 | 0.3218 | — | pass |
| 高对比街拍 | TIFF8 sRGB | 480×320 | 0.0086 | 0.3218 | — | pass |
| 高对比街拍 | TIFF16 sRGB | 480×320 | 0.0066 | 0.0501 | — | pass |
| 高对比街拍 | JPEG displayP3 | 480×320 | 0.0118 | 0.4120 | — | pass |
| 高对比街拍 | TIFF8 displayP3 | 480×320 | 0.0118 | 0.4120 | — | pass |
| 高对比街拍 | TIFF16 displayP3 | 480×320 | 0.0075 | 0.0520 | — | pass |
| 高对比街拍 | JPEG adobeRGB1998 | 480×320 | 0.0155 | 0.4366 | — | pass |
| 高对比街拍 | TIFF8 adobeRGB1998 | 480×320 | 0.0155 | 0.4366 | — | pass |
| 高对比街拍 | TIFF16 adobeRGB1998 | 480×320 | 0.0132 | 0.0542 | — | pass |
| 中性扫描 | preview | 480×320 | 0.0012 | 0.0000 | 0.3076 | pass |
| 中性扫描 | preview thumb | 240×160 | 0.1118 | 0.9604 | — | pass |
| 中性扫描 | detail | 279×164 | 0.0021 | 0.0556 | — | pass |
| 中性扫描 | thumb | 240×160 | 0.0012 | 0.0000 | — | pass |
| 中性扫描 | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| 中性扫描 | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| 中性扫描 | TIFF16 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| 中性扫描 | JPEG displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| 中性扫描 | TIFF8 displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| 中性扫描 | TIFF16 displayP3 | 480×320 | 0.0012 | 0.0051 | — | pass |
| 中性扫描 | JPEG adobeRGB1998 | 480×320 | 0.0127 | 0.4238 | — | pass |
| 中性扫描 | TIFF8 adobeRGB1998 | 480×320 | 0.0127 | 0.4238 | — | pass |
| 中性扫描 | TIFF16 adobeRGB1998 | 480×320 | 0.0085 | 0.0151 | — | pass |
| kodak-gold-200 | preview | 480×320 | 0.0209 | 0.5957 | 0.2100 | pass |
| kodak-gold-200 | preview thumb | 240×160 | 0.1383 | 0.9830 | — | pass |
| kodak-gold-200 | detail | 279×164 | 0.0220 | 0.4938 | — | pass |
| kodak-gold-200 | thumb | 240×160 | 0.0203 | 0.5928 | — | pass |
| kodak-gold-200 | JPEG sRGB | 480×320 | 0.0164 | 0.5180 | — | pass |
| kodak-gold-200 | TIFF8 sRGB | 480×320 | 0.0164 | 0.5180 | — | pass |
| kodak-gold-200 | TIFF16 sRGB | 480×320 | 0.0106 | 0.0770 | — | pass |
| kodak-gold-200 | JPEG displayP3 | 480×320 | 0.0209 | 0.5957 | — | pass |
| kodak-gold-200 | TIFF8 displayP3 | 480×320 | 0.0209 | 0.5957 | — | pass |
| kodak-gold-200 | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0784 | — | pass |
| kodak-gold-200 | JPEG adobeRGB1998 | 480×320 | 0.0184 | 0.5428 | — | pass |
| kodak-gold-200 | TIFF8 adobeRGB1998 | 480×320 | 0.0184 | 0.5428 | — | pass |
| kodak-gold-200 | TIFF16 adobeRGB1998 | 480×320 | 0.0142 | 0.0767 | — | pass |
| kodak-portra-160 | preview | 480×320 | 0.0228 | 0.5820 | 0.2930 | pass |
| kodak-portra-160 | preview thumb | 240×160 | 0.1410 | 1.0063 | — | pass |
| kodak-portra-160 | detail | 279×164 | 0.0232 | 0.4446 | — | pass |
| kodak-portra-160 | thumb | 240×160 | 0.0225 | 0.5784 | — | pass |
| kodak-portra-160 | JPEG sRGB | 480×320 | 0.0204 | 0.5283 | — | pass |
| kodak-portra-160 | TIFF8 sRGB | 480×320 | 0.0204 | 0.5283 | — | pass |
| kodak-portra-160 | TIFF16 sRGB | 480×320 | 0.0138 | 0.1013 | — | pass |
| kodak-portra-160 | JPEG displayP3 | 480×320 | 0.0228 | 0.5820 | — | pass |
| kodak-portra-160 | TIFF8 displayP3 | 480×320 | 0.0228 | 0.5820 | — | pass |
| kodak-portra-160 | TIFF16 displayP3 | 480×320 | 0.0140 | 0.1018 | — | pass |
| kodak-portra-160 | JPEG adobeRGB1998 | 480×320 | 0.0245 | 0.6186 | — | pass |
| kodak-portra-160 | TIFF8 adobeRGB1998 | 480×320 | 0.0245 | 0.6186 | — | pass |
| kodak-portra-160 | TIFF16 adobeRGB1998 | 480×320 | 0.0179 | 0.0993 | — | pass |
| kodak-portra-400 | preview | 480×320 | 0.0191 | 0.5867 | 0.2075 | pass |
| kodak-portra-400 | preview thumb | 240×160 | 0.1405 | 1.0615 | — | pass |
| kodak-portra-400 | detail | 279×164 | 0.0221 | 0.4514 | — | pass |
| kodak-portra-400 | thumb | 240×160 | 0.0184 | 0.5501 | — | pass |
| kodak-portra-400 | JPEG sRGB | 480×320 | 0.0166 | 0.4749 | — | pass |
| kodak-portra-400 | TIFF8 sRGB | 480×320 | 0.0166 | 0.4749 | — | pass |
| kodak-portra-400 | TIFF16 sRGB | 480×320 | 0.0105 | 0.0618 | — | pass |
| kodak-portra-400 | JPEG displayP3 | 480×320 | 0.0191 | 0.5867 | — | pass |
| kodak-portra-400 | TIFF8 displayP3 | 480×320 | 0.0191 | 0.5867 | — | pass |
| kodak-portra-400 | TIFF16 displayP3 | 480×320 | 0.0107 | 0.0616 | — | pass |
| kodak-portra-400 | JPEG adobeRGB1998 | 480×320 | 0.0191 | 0.5463 | — | pass |
| kodak-portra-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0191 | 0.5463 | — | pass |
| kodak-portra-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0143 | 0.0613 | — | pass |
| kodak-colorplus-200 | preview | 480×320 | 0.0181 | 0.5767 | 0.1709 | pass |
| kodak-colorplus-200 | preview thumb | 240×160 | 0.1458 | 1.0507 | — | pass |
| kodak-colorplus-200 | detail | 279×164 | 0.0207 | 0.4401 | — | pass |
| kodak-colorplus-200 | thumb | 240×160 | 0.0194 | 0.5899 | — | pass |
| kodak-colorplus-200 | JPEG sRGB | 480×320 | 0.0151 | 0.5037 | — | pass |
| kodak-colorplus-200 | TIFF8 sRGB | 480×320 | 0.0151 | 0.5037 | — | pass |
| kodak-colorplus-200 | TIFF16 sRGB | 480×320 | 0.0097 | 0.0614 | — | pass |
| kodak-colorplus-200 | JPEG displayP3 | 480×320 | 0.0181 | 0.5767 | — | pass |
| kodak-colorplus-200 | TIFF8 displayP3 | 480×320 | 0.0181 | 0.5767 | — | pass |
| kodak-colorplus-200 | TIFF16 displayP3 | 480×320 | 0.0099 | 0.0615 | — | pass |
| kodak-colorplus-200 | JPEG adobeRGB1998 | 480×320 | 0.0162 | 0.5048 | — | pass |
| kodak-colorplus-200 | TIFF8 adobeRGB1998 | 480×320 | 0.0162 | 0.5048 | — | pass |
| kodak-colorplus-200 | TIFF16 adobeRGB1998 | 480×320 | 0.0131 | 0.0607 | — | pass |
| kodak-ultramax-400 | preview | 480×320 | 0.0189 | 0.6058 | 0.2368 | pass |
| kodak-ultramax-400 | preview thumb | 240×160 | 0.1384 | 1.0455 | — | pass |
| kodak-ultramax-400 | detail | 279×164 | 0.0191 | 0.4455 | — | pass |
| kodak-ultramax-400 | thumb | 240×160 | 0.0201 | 0.6063 | — | pass |
| kodak-ultramax-400 | JPEG sRGB | 480×320 | 0.0148 | 0.4777 | — | pass |
| kodak-ultramax-400 | TIFF8 sRGB | 480×320 | 0.0148 | 0.4777 | — | pass |
| kodak-ultramax-400 | TIFF16 sRGB | 480×320 | 0.0099 | 0.0707 | — | pass |
| kodak-ultramax-400 | JPEG displayP3 | 480×320 | 0.0189 | 0.6058 | — | pass |
| kodak-ultramax-400 | TIFF8 displayP3 | 480×320 | 0.0189 | 0.6058 | — | pass |
| kodak-ultramax-400 | TIFF16 displayP3 | 480×320 | 0.0102 | 0.0713 | — | pass |
| kodak-ultramax-400 | JPEG adobeRGB1998 | 480×320 | 0.0182 | 0.5454 | — | pass |
| kodak-ultramax-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0182 | 0.5454 | — | pass |
| kodak-ultramax-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0134 | 0.0683 | — | pass |
| fujicolor-c200 | preview | 480×320 | 0.0180 | 0.5715 | 0.3613 | pass |
| fujicolor-c200 | preview thumb | 240×160 | 0.1377 | 0.9747 | — | pass |
| fujicolor-c200 | detail | 279×164 | 0.0213 | 0.4472 | — | pass |
| fujicolor-c200 | thumb | 240×160 | 0.0183 | 0.5834 | — | pass |
| fujicolor-c200 | JPEG sRGB | 480×320 | 0.0174 | 0.4935 | — | pass |
| fujicolor-c200 | TIFF8 sRGB | 480×320 | 0.0174 | 0.4935 | — | pass |
| fujicolor-c200 | TIFF16 sRGB | 480×320 | 0.0107 | 0.0664 | — | pass |
| fujicolor-c200 | JPEG displayP3 | 480×320 | 0.0180 | 0.5715 | — | pass |
| fujicolor-c200 | TIFF8 displayP3 | 480×320 | 0.0180 | 0.5715 | — | pass |
| fujicolor-c200 | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0661 | — | pass |
| fujicolor-c200 | JPEG adobeRGB1998 | 480×320 | 0.0174 | 0.5275 | — | pass |
| fujicolor-c200 | TIFF8 adobeRGB1998 | 480×320 | 0.0174 | 0.5275 | — | pass |
| fujicolor-c200 | TIFF16 adobeRGB1998 | 480×320 | 0.0143 | 0.0629 | — | pass |
| fujifilm-superia-400 | preview | 480×320 | 0.0180 | 0.5747 | 0.2051 | pass |
| fujifilm-superia-400 | preview thumb | 240×160 | 0.1331 | 0.9444 | — | pass |
| fujifilm-superia-400 | detail | 279×164 | 0.0211 | 0.4928 | — | pass |
| fujifilm-superia-400 | thumb | 240×160 | 0.0179 | 0.5671 | — | pass |
| fujifilm-superia-400 | JPEG sRGB | 480×320 | 0.0143 | 0.4629 | — | pass |
| fujifilm-superia-400 | TIFF8 sRGB | 480×320 | 0.0143 | 0.4629 | — | pass |
| fujifilm-superia-400 | TIFF16 sRGB | 480×320 | 0.0099 | 0.0682 | — | pass |
| fujifilm-superia-400 | JPEG displayP3 | 480×320 | 0.0180 | 0.5747 | — | pass |
| fujifilm-superia-400 | TIFF8 displayP3 | 480×320 | 0.0180 | 0.5747 | — | pass |
| fujifilm-superia-400 | TIFF16 displayP3 | 480×320 | 0.0102 | 0.0671 | — | pass |
| fujifilm-superia-400 | JPEG adobeRGB1998 | 480×320 | 0.0156 | 0.4837 | — | pass |
| fujifilm-superia-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0156 | 0.4837 | — | pass |
| fujifilm-superia-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0132 | 0.0636 | — | pass |
| cinestill-800t | preview | 480×320 | 0.0162 | 0.5229 | 0.3418 | pass |
| cinestill-800t | preview thumb | 240×160 | 0.1375 | 1.0681 | — | pass |
| cinestill-800t | detail | 279×164 | 0.0190 | 0.4467 | — | pass |
| cinestill-800t | thumb | 240×160 | 0.0183 | 0.5764 | — | pass |
| cinestill-800t | JPEG sRGB | 480×320 | 0.0147 | 0.4640 | — | pass |
| cinestill-800t | TIFF8 sRGB | 480×320 | 0.0147 | 0.4640 | — | pass |
| cinestill-800t | TIFF16 sRGB | 480×320 | 0.0094 | 0.0590 | — | pass |
| cinestill-800t | JPEG displayP3 | 480×320 | 0.0162 | 0.5229 | — | pass |
| cinestill-800t | TIFF8 displayP3 | 480×320 | 0.0162 | 0.5229 | — | pass |
| cinestill-800t | TIFF16 displayP3 | 480×320 | 0.0097 | 0.0590 | — | pass |
| cinestill-800t | JPEG adobeRGB1998 | 480×320 | 0.0173 | 0.4895 | — | pass |
| cinestill-800t | TIFF8 adobeRGB1998 | 480×320 | 0.0173 | 0.4895 | — | pass |
| cinestill-800t | TIFF16 adobeRGB1998 | 480×320 | 0.0131 | 0.0572 | — | pass |
| ilford-hp5-plus | preview | 480×320 | 0.0075 | 0.3210 | 0.0806 | pass |
| ilford-hp5-plus | preview thumb | 240×160 | 0.0445 | 0.3957 | — | pass |
| ilford-hp5-plus | detail | 279×164 | 0.0114 | 0.3442 | — | pass |
| ilford-hp5-plus | thumb | 240×160 | 0.0083 | 0.3284 | — | pass |
| ilford-hp5-plus | JPEG sRGB | 480×320 | 0.0075 | 0.3210 | — | pass |
| ilford-hp5-plus | TIFF8 sRGB | 480×320 | 0.0075 | 0.3210 | — | pass |
| ilford-hp5-plus | TIFF16 sRGB | 480×320 | 0.0079 | 0.0450 | — | pass |
| ilford-hp5-plus | JPEG displayP3 | 480×320 | 0.0075 | 0.3210 | — | pass |
| ilford-hp5-plus | TIFF8 displayP3 | 480×320 | 0.0075 | 0.3210 | — | pass |
| ilford-hp5-plus | TIFF16 displayP3 | 480×320 | 0.0081 | 0.0450 | — | pass |
| ilford-hp5-plus | JPEG adobeRGB1998 | 480×320 | 0.0074 | 0.3535 | — | pass |
| ilford-hp5-plus | TIFF8 adobeRGB1998 | 480×320 | 0.0074 | 0.3535 | — | pass |
| ilford-hp5-plus | TIFF16 adobeRGB1998 | 480×320 | 0.0106 | 0.0401 | — | pass |
| kodak-tri-x-400 | preview | 480×320 | 0.0071 | 0.3175 | 0.0586 | pass |
| kodak-tri-x-400 | preview thumb | 240×160 | 0.0486 | 0.3974 | — | pass |
| kodak-tri-x-400 | detail | 279×164 | 0.0113 | 0.3442 | — | pass |
| kodak-tri-x-400 | thumb | 240×160 | 0.0076 | 0.3277 | — | pass |
| kodak-tri-x-400 | JPEG sRGB | 480×320 | 0.0071 | 0.3175 | — | pass |
| kodak-tri-x-400 | TIFF8 sRGB | 480×320 | 0.0071 | 0.3175 | — | pass |
| kodak-tri-x-400 | TIFF16 sRGB | 480×320 | 0.0076 | 0.0585 | — | pass |
| kodak-tri-x-400 | JPEG displayP3 | 480×320 | 0.0071 | 0.3175 | — | pass |
| kodak-tri-x-400 | TIFF8 displayP3 | 480×320 | 0.0071 | 0.3175 | — | pass |
| kodak-tri-x-400 | TIFF16 displayP3 | 480×320 | 0.0077 | 0.0585 | — | pass |
| kodak-tri-x-400 | JPEG adobeRGB1998 | 480×320 | 0.0070 | 0.3534 | — | pass |
| kodak-tri-x-400 | TIFF8 adobeRGB1998 | 480×320 | 0.0070 | 0.3534 | — | pass |
| kodak-tri-x-400 | TIFF16 adobeRGB1998 | 480×320 | 0.0105 | 0.0513 | — | pass |
| generic-color-negative | preview | 480×320 | 0.0158 | 0.4384 | 0.2222 | pass |
| generic-color-negative | preview thumb | 240×160 | 0.1123 | 0.8722 | — | pass |
| generic-color-negative | detail | 279×164 | 0.0226 | 0.4409 | — | pass |
| generic-color-negative | thumb | 240×160 | 0.0178 | 0.4892 | — | pass |
| generic-color-negative | JPEG sRGB | 480×320 | 0.0117 | 0.3699 | — | pass |
| generic-color-negative | TIFF8 sRGB | 480×320 | 0.0117 | 0.3699 | — | pass |
| generic-color-negative | TIFF16 sRGB | 480×320 | 0.0102 | 0.0646 | — | pass |
| generic-color-negative | JPEG displayP3 | 480×320 | 0.0158 | 0.4384 | — | pass |
| generic-color-negative | TIFF8 displayP3 | 480×320 | 0.0158 | 0.4384 | — | pass |
| generic-color-negative | TIFF16 displayP3 | 480×320 | 0.0110 | 0.0706 | — | pass |
| generic-color-negative | JPEG adobeRGB1998 | 480×320 | 0.0147 | 0.4214 | — | pass |
| generic-color-negative | TIFF8 adobeRGB1998 | 480×320 | 0.0147 | 0.4214 | — | pass |
| generic-color-negative | TIFF16 adobeRGB1998 | 480×320 | 0.0142 | 0.0674 | — | pass |
| generic-bw-negative | preview | 480×320 | 0.0081 | 0.3308 | 0.0879 | pass |
| generic-bw-negative | preview thumb | 240×160 | 0.0419 | 0.3925 | — | pass |
| generic-bw-negative | detail | 279×164 | 0.0115 | 0.3431 | — | pass |
| generic-bw-negative | thumb | 240×160 | 0.0080 | 0.3255 | — | pass |
| generic-bw-negative | JPEG sRGB | 480×320 | 0.0081 | 0.3308 | — | pass |
| generic-bw-negative | TIFF8 sRGB | 480×320 | 0.0081 | 0.3308 | — | pass |
| generic-bw-negative | TIFF16 sRGB | 480×320 | 0.0079 | 0.0476 | — | pass |
| generic-bw-negative | JPEG displayP3 | 480×320 | 0.0081 | 0.3308 | — | pass |
| generic-bw-negative | TIFF8 displayP3 | 480×320 | 0.0081 | 0.3308 | — | pass |
| generic-bw-negative | TIFF16 displayP3 | 480×320 | 0.0081 | 0.0476 | — | pass |
| generic-bw-negative | JPEG adobeRGB1998 | 480×320 | 0.0075 | 0.3535 | — | pass |
| generic-bw-negative | TIFF8 adobeRGB1998 | 480×320 | 0.0075 | 0.3535 | — | pass |
| generic-bw-negative | TIFF16 adobeRGB1998 | 480×320 | 0.0108 | 0.0426 | — | pass |
| legacy-tone | preview | 480×320 | 0.0065 | 0.3018 | 0.2222 | pass |
| legacy-tone | preview thumb | 240×160 | 0.1243 | 1.0698 | — | pass |
| legacy-tone | detail | 279×164 | 0.0048 | 0.1943 | — | pass |
| legacy-tone | thumb | 240×160 | 0.0070 | 0.3253 | — | pass |
| legacy-tone | JPEG sRGB | 480×320 | 0.0061 | 0.2977 | — | pass |
| legacy-tone | TIFF8 sRGB | 480×320 | 0.0061 | 0.2977 | — | pass |
| legacy-tone | TIFF16 sRGB | 480×320 | 0.0035 | 0.0337 | — | pass |
| legacy-tone | JPEG displayP3 | 480×320 | 0.0065 | 0.3018 | — | pass |
| legacy-tone | TIFF8 displayP3 | 480×320 | 0.0065 | 0.3018 | — | pass |
| legacy-tone | TIFF16 displayP3 | 480×320 | 0.0042 | 0.0411 | — | pass |
| legacy-tone | JPEG adobeRGB1998 | 480×320 | 0.0134 | 0.4622 | — | pass |
| legacy-tone | TIFF8 adobeRGB1998 | 480×320 | 0.0134 | 0.4622 | — | pass |
| legacy-tone | TIFF16 adobeRGB1998 | 480×320 | 0.0101 | 0.0493 | — | pass |
| levels-lift | preview | 480×320 | 0.0222 | 0.5746 | 0.2368 | pass |
| levels-lift | preview thumb | 240×160 | 0.1290 | 1.0212 | — | pass |
| levels-lift | detail | 279×164 | 0.0361 | 0.5271 | — | pass |
| levels-lift | thumb | 240×160 | 0.0229 | 0.5728 | — | pass |
| levels-lift | JPEG sRGB | 480×320 | 0.0148 | 0.4795 | — | pass |
| levels-lift | TIFF8 sRGB | 480×320 | 0.0148 | 0.4795 | — | pass |
| levels-lift | TIFF16 sRGB | 480×320 | 0.0131 | 0.0800 | — | pass |
| levels-lift | JPEG displayP3 | 480×320 | 0.0222 | 0.5746 | — | pass |
| levels-lift | TIFF8 displayP3 | 480×320 | 0.0222 | 0.5746 | — | pass |
| levels-lift | TIFF16 displayP3 | 480×320 | 0.0144 | 0.0872 | — | pass |
| levels-lift | JPEG adobeRGB1998 | 480×320 | 0.0251 | 0.6082 | — | pass |
| levels-lift | TIFF8 adobeRGB1998 | 480×320 | 0.0251 | 0.6082 | — | pass |
| levels-lift | TIFF16 adobeRGB1998 | 480×320 | 0.0190 | 0.0933 | — | pass |
| mono-none | preview | 480×320 | 0.0057 | 0.2807 | 0.1025 | pass |
| mono-none | preview thumb | 240×160 | 0.0416 | 0.3957 | — | pass |
| mono-none | detail | 279×164 | 0.0088 | 0.3000 | — | pass |
| mono-none | thumb | 240×160 | 0.0059 | 0.2933 | — | pass |
| mono-none | JPEG sRGB | 480×320 | 0.0057 | 0.2807 | — | pass |
| mono-none | TIFF8 sRGB | 480×320 | 0.0057 | 0.2807 | — | pass |
| mono-none | TIFF16 sRGB | 480×320 | 0.0059 | 0.0312 | — | pass |
| mono-none | JPEG displayP3 | 480×320 | 0.0057 | 0.2807 | — | pass |
| mono-none | TIFF8 displayP3 | 480×320 | 0.0057 | 0.2807 | — | pass |
| mono-none | TIFF16 displayP3 | 480×320 | 0.0061 | 0.0312 | — | pass |
| mono-none | JPEG adobeRGB1998 | 480×320 | 0.0069 | 0.3318 | — | pass |
| mono-none | TIFF8 adobeRGB1998 | 480×320 | 0.0069 | 0.3318 | — | pass |
| mono-none | TIFF16 adobeRGB1998 | 480×320 | 0.0097 | 0.0380 | — | pass |
| mono-yellow | preview | 480×320 | 0.0059 | 0.2665 | 0.0830 | pass |
| mono-yellow | preview thumb | 240×160 | 0.0464 | 0.3936 | — | pass |
| mono-yellow | detail | 279×164 | 0.0088 | 0.2949 | — | pass |
| mono-yellow | thumb | 240×160 | 0.0064 | 0.2665 | — | pass |
| mono-yellow | JPEG sRGB | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-yellow | TIFF8 sRGB | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-yellow | TIFF16 sRGB | 480×320 | 0.0059 | 0.0317 | — | pass |
| mono-yellow | JPEG displayP3 | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-yellow | TIFF8 displayP3 | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-yellow | TIFF16 displayP3 | 480×320 | 0.0061 | 0.0317 | — | pass |
| mono-yellow | JPEG adobeRGB1998 | 480×320 | 0.0071 | 0.3041 | — | pass |
| mono-yellow | TIFF8 adobeRGB1998 | 480×320 | 0.0071 | 0.3041 | — | pass |
| mono-yellow | TIFF16 adobeRGB1998 | 480×320 | 0.0102 | 0.0387 | — | pass |
| mono-orange | preview | 480×320 | 0.0059 | 0.2665 | 0.0806 | pass |
| mono-orange | preview thumb | 240×160 | 0.0444 | 0.3936 | — | pass |
| mono-orange | detail | 279×164 | 0.0081 | 0.2949 | — | pass |
| mono-orange | thumb | 240×160 | 0.0060 | 0.2678 | — | pass |
| mono-orange | JPEG sRGB | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-orange | TIFF8 sRGB | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-orange | TIFF16 sRGB | 480×320 | 0.0060 | 0.0333 | — | pass |
| mono-orange | JPEG displayP3 | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-orange | TIFF8 displayP3 | 480×320 | 0.0059 | 0.2665 | — | pass |
| mono-orange | TIFF16 displayP3 | 480×320 | 0.0061 | 0.0333 | — | pass |
| mono-orange | JPEG adobeRGB1998 | 480×320 | 0.0069 | 0.3041 | — | pass |
| mono-orange | TIFF8 adobeRGB1998 | 480×320 | 0.0069 | 0.3041 | — | pass |
| mono-orange | TIFF16 adobeRGB1998 | 480×320 | 0.0102 | 0.0398 | — | pass |
| mono-red | preview | 480×320 | 0.0045 | 0.2513 | 0.2612 | pass |
| mono-red | preview thumb | 240×160 | 0.0426 | 0.3957 | — | pass |
| mono-red | detail | 279×164 | 0.0082 | 0.3152 | — | pass |
| mono-red | thumb | 240×160 | 0.0044 | 0.2586 | — | pass |
| mono-red | JPEG sRGB | 480×320 | 0.0044 | 0.2513 | — | pass |
| mono-red | TIFF8 sRGB | 480×320 | 0.0044 | 0.2513 | — | pass |
| mono-red | TIFF16 sRGB | 480×320 | 0.0045 | 0.0369 | — | pass |
| mono-red | JPEG displayP3 | 480×320 | 0.0045 | 0.2513 | — | pass |
| mono-red | TIFF8 displayP3 | 480×320 | 0.0045 | 0.2513 | — | pass |
| mono-red | TIFF16 displayP3 | 480×320 | 0.0046 | 0.0369 | — | pass |
| mono-red | JPEG adobeRGB1998 | 480×320 | 0.0051 | 0.2700 | — | pass |
| mono-red | TIFF8 adobeRGB1998 | 480×320 | 0.0051 | 0.2700 | — | pass |
| mono-red | TIFF16 adobeRGB1998 | 480×320 | 0.0085 | 0.0437 | — | pass |
| mono-green | preview | 480×320 | 0.0048 | 0.2651 | 0.0977 | pass |
| mono-green | preview thumb | 240×160 | 0.0434 | 0.3925 | — | pass |
| mono-green | detail | 279×164 | 0.0068 | 0.2966 | — | pass |
| mono-green | thumb | 240×160 | 0.0049 | 0.2868 | — | pass |
| mono-green | JPEG sRGB | 480×320 | 0.0048 | 0.2651 | — | pass |
| mono-green | TIFF8 sRGB | 480×320 | 0.0048 | 0.2651 | — | pass |
| mono-green | TIFF16 sRGB | 480×320 | 0.0049 | 0.0307 | — | pass |
| mono-green | JPEG displayP3 | 480×320 | 0.0048 | 0.2651 | — | pass |
| mono-green | TIFF8 displayP3 | 480×320 | 0.0048 | 0.2651 | — | pass |
| mono-green | TIFF16 displayP3 | 480×320 | 0.0050 | 0.0307 | — | pass |
| mono-green | JPEG adobeRGB1998 | 480×320 | 0.0054 | 0.3022 | — | pass |
| mono-green | TIFF8 adobeRGB1998 | 480×320 | 0.0054 | 0.3022 | — | pass |
| mono-green | TIFF16 adobeRGB1998 | 480×320 | 0.0088 | 0.0389 | — | pass |
| tone-none | preview | 480×320 | 0.0450 | 0.9649 | 0.1782 | pass |
| tone-none | preview thumb | 240×160 | 0.2070 | 1.1731 | — | pass |
| tone-none | detail | 279×164 | 0.0723 | 0.9840 | — | pass |
| tone-none | thumb | 240×160 | 0.0465 | 0.9637 | — | pass |
| tone-none | JPEG sRGB | 480×320 | 0.0374 | 0.7960 | — | pass |
| tone-none | TIFF8 sRGB | 480×320 | 0.0374 | 0.7960 | — | pass |
| tone-none | TIFF16 sRGB | 480×320 | 0.0080 | 0.0486 | — | pass |
| tone-none | JPEG displayP3 | 480×320 | 0.0450 | 0.9649 | — | pass |
| tone-none | TIFF8 displayP3 | 480×320 | 0.0450 | 0.9649 | — | pass |
| tone-none | TIFF16 displayP3 | 480×320 | 0.0084 | 0.0546 | — | pass |
| tone-none | JPEG adobeRGB1998 | 480×320 | 0.0502 | 1.0402 | — | pass |
| tone-none | TIFF8 adobeRGB1998 | 480×320 | 0.0502 | 1.0402 | — | pass |
| tone-none | TIFF16 adobeRGB1998 | 480×320 | 0.0123 | 0.0558 | — | pass |
| tone-selenium | preview | 450×300 | 0.0467 | 0.9110 | 0.0439 | pass |
| tone-selenium | preview thumb | 240×160 | 0.0645 | 0.9288 | — | pass |
| tone-selenium | detail | 262×153 | 0.0709 | 0.9141 | — | pass |
| tone-selenium | thumb | 240×160 | 0.0474 | 0.9117 | — | pass |
| tone-selenium | JPEG sRGB | 450×300 | 0.0390 | 0.7699 | — | pass |
| tone-selenium | TIFF8 sRGB | 450×300 | 0.0390 | 0.7699 | — | pass |
| tone-selenium | TIFF16 sRGB | 450×300 | 0.0098 | 0.0582 | — | pass |
| tone-selenium | JPEG displayP3 | 450×300 | 0.0467 | 0.9110 | — | pass |
| tone-selenium | TIFF8 displayP3 | 450×300 | 0.0467 | 0.9110 | — | pass |
| tone-selenium | TIFF16 displayP3 | 450×300 | 0.0101 | 0.0627 | — | pass |
| tone-selenium | JPEG adobeRGB1998 | 450×300 | 0.0508 | 0.9111 | — | pass |
| tone-selenium | TIFF8 adobeRGB1998 | 450×300 | 0.0508 | 0.9111 | — | pass |
| tone-selenium | TIFF16 adobeRGB1998 | 450×300 | 0.0136 | 0.0632 | — | pass |
| tone-sepia | preview | 404×236 | 0.0550 | 0.8062 | 0.0708 | pass |
| tone-sepia | preview thumb | 240×141 | 0.0834 | 0.8546 | — | pass |
| tone-sepia | detail | 235×121 | 0.0681 | 0.8354 | — | pass |
| tone-sepia | thumb | 240×141 | 0.0517 | 0.8014 | — | pass |
| tone-sepia | JPEG sRGB | 404×236 | 0.0449 | 0.6684 | — | pass |
| tone-sepia | TIFF8 sRGB | 404×236 | 0.0449 | 0.6684 | — | pass |
| tone-sepia | TIFF16 sRGB | 404×236 | 0.0146 | 0.0603 | — | pass |
| tone-sepia | JPEG displayP3 | 404×236 | 0.0550 | 0.8062 | — | pass |
| tone-sepia | TIFF8 displayP3 | 404×236 | 0.0550 | 0.8062 | — | pass |
| tone-sepia | TIFF16 displayP3 | 404×236 | 0.0151 | 0.0660 | — | pass |
| tone-sepia | JPEG adobeRGB1998 | 404×236 | 0.0591 | 0.8403 | — | pass |
| tone-sepia | TIFF8 adobeRGB1998 | 404×236 | 0.0591 | 0.8403 | — | pass |
| tone-sepia | TIFF16 adobeRGB1998 | 404×236 | 0.0160 | 0.0668 | — | pass |
| tone-cold | preview | 480×320 | 0.0383 | 0.8367 | 0.1855 | pass |
| tone-cold | preview thumb | 240×160 | 0.1825 | 1.1065 | — | pass |
| tone-cold | detail | 279×164 | 0.0627 | 0.8556 | — | pass |
| tone-cold | thumb | 240×160 | 0.0384 | 0.8367 | — | pass |
| tone-cold | JPEG sRGB | 480×320 | 0.0331 | 0.7147 | — | pass |
| tone-cold | TIFF8 sRGB | 480×320 | 0.0331 | 0.7147 | — | pass |
| tone-cold | TIFF16 sRGB | 480×320 | 0.0084 | 0.0557 | — | pass |
| tone-cold | JPEG displayP3 | 480×320 | 0.0383 | 0.8367 | — | pass |
| tone-cold | TIFF8 displayP3 | 480×320 | 0.0383 | 0.8367 | — | pass |
| tone-cold | TIFF16 displayP3 | 480×320 | 0.0089 | 0.0640 | — | pass |
| tone-cold | JPEG adobeRGB1998 | 480×320 | 0.0438 | 0.8528 | — | pass |
| tone-cold | TIFF8 adobeRGB1998 | 480×320 | 0.0438 | 0.8528 | — | pass |
| tone-cold | TIFF16 adobeRGB1998 | 480×320 | 0.0128 | 0.0668 | — | pass |
| curve-soft | preview | 480×320 | 0.0203 | 0.5937 | 0.2222 | pass |
| curve-soft | preview thumb | 240×160 | 0.1199 | 1.0295 | — | pass |
| curve-soft | detail | 279×164 | 0.0233 | 0.4800 | — | pass |
| curve-soft | thumb | 240×160 | 0.0222 | 0.5967 | — | pass |
| curve-soft | JPEG sRGB | 480×320 | 0.0170 | 0.4976 | — | pass |
| curve-soft | TIFF8 sRGB | 480×320 | 0.0170 | 0.4976 | — | pass |
| curve-soft | TIFF16 sRGB | 480×320 | 0.0122 | 0.0827 | — | pass |
| curve-soft | JPEG displayP3 | 480×320 | 0.0203 | 0.5937 | — | pass |
| curve-soft | TIFF8 displayP3 | 480×320 | 0.0203 | 0.5937 | — | pass |
| curve-soft | TIFF16 displayP3 | 480×320 | 0.0134 | 0.0859 | — | pass |
| curve-soft | JPEG adobeRGB1998 | 480×320 | 0.0237 | 0.5926 | — | pass |
| curve-soft | TIFF8 adobeRGB1998 | 480×320 | 0.0237 | 0.5926 | — | pass |
| curve-soft | TIFF16 adobeRGB1998 | 480×320 | 0.0181 | 0.0889 | — | pass |
| curve-strong | preview | 480×320 | 0.0185 | 0.5481 | 0.2637 | pass |
| curve-strong | preview thumb | 240×160 | 0.1046 | 0.9961 | — | pass |
| curve-strong | detail | 279×164 | 0.0226 | 0.4790 | — | pass |
| curve-strong | thumb | 240×160 | 0.0188 | 0.5394 | — | pass |
| curve-strong | JPEG sRGB | 480×320 | 0.0184 | 0.5124 | — | pass |
| curve-strong | TIFF8 sRGB | 480×320 | 0.0184 | 0.5124 | — | pass |
| curve-strong | TIFF16 sRGB | 480×320 | 0.0121 | 0.0817 | — | pass |
| curve-strong | JPEG displayP3 | 480×320 | 0.0185 | 0.5481 | — | pass |
| curve-strong | TIFF8 displayP3 | 480×320 | 0.0185 | 0.5481 | — | pass |
| curve-strong | TIFF16 displayP3 | 480×320 | 0.0134 | 0.0823 | — | pass |
| curve-strong | JPEG adobeRGB1998 | 480×320 | 0.0228 | 0.5924 | — | pass |
| curve-strong | TIFF8 adobeRGB1998 | 480×320 | 0.0228 | 0.5924 | — | pass |
| curve-strong | TIFF16 adobeRGB1998 | 480×320 | 0.0180 | 0.0861 | — | pass |
| curve-faded | preview | 480×320 | 0.0212 | 0.5937 | 0.2222 | pass |
| curve-faded | preview thumb | 240×160 | 0.1279 | 1.0309 | — | pass |
| curve-faded | detail | 279×164 | 0.0306 | 0.5464 | — | pass |
| curve-faded | thumb | 240×160 | 0.0218 | 0.5958 | — | pass |
| curve-faded | JPEG sRGB | 480×320 | 0.0185 | 0.5284 | — | pass |
| curve-faded | TIFF8 sRGB | 480×320 | 0.0185 | 0.5284 | — | pass |
| curve-faded | TIFF16 sRGB | 480×320 | 0.0134 | 0.0866 | — | pass |
| curve-faded | JPEG displayP3 | 480×320 | 0.0212 | 0.5937 | — | pass |
| curve-faded | TIFF8 displayP3 | 480×320 | 0.0212 | 0.5937 | — | pass |
| curve-faded | TIFF16 displayP3 | 480×320 | 0.0136 | 0.0871 | — | pass |
| curve-faded | JPEG adobeRGB1998 | 480×320 | 0.0231 | 0.6007 | — | pass |
| curve-faded | TIFF8 adobeRGB1998 | 480×320 | 0.0231 | 0.6007 | — | pass |
| curve-faded | TIFF16 adobeRGB1998 | 480×320 | 0.0182 | 0.0874 | — | pass |
| curve-bright | preview | 480×320 | 0.0206 | 0.5983 | 0.2466 | pass |
| curve-bright | preview thumb | 240×160 | 0.1173 | 0.9895 | — | pass |
| curve-bright | detail | 279×164 | 0.0237 | 0.4741 | — | pass |
| curve-bright | thumb | 240×160 | 0.0209 | 0.5822 | — | pass |
| curve-bright | JPEG sRGB | 480×320 | 0.0168 | 0.5004 | — | pass |
| curve-bright | TIFF8 sRGB | 480×320 | 0.0168 | 0.5004 | — | pass |
| curve-bright | TIFF16 sRGB | 480×320 | 0.0125 | 0.0900 | — | pass |
| curve-bright | JPEG displayP3 | 480×320 | 0.0206 | 0.5983 | — | pass |
| curve-bright | TIFF8 displayP3 | 480×320 | 0.0206 | 0.5983 | — | pass |
| curve-bright | TIFF16 displayP3 | 480×320 | 0.0137 | 0.0972 | — | pass |
| curve-bright | JPEG adobeRGB1998 | 480×320 | 0.0252 | 0.6125 | — | pass |
| curve-bright | TIFF8 adobeRGB1998 | 480×320 | 0.0252 | 0.6125 | — | pass |
| curve-bright | TIFF16 adobeRGB1998 | 480×320 | 0.0184 | 0.0996 | — | pass |
| curve-channels | preview | 404×236 | 0.0317 | 0.6140 | 0.1514 | pass |
| curve-channels | preview thumb | 240×141 | 0.0455 | 0.6638 | — | pass |
| curve-channels | detail | 235×121 | 0.0204 | 0.4435 | — | pass |
| curve-channels | thumb | 240×141 | 0.0325 | 0.5988 | — | pass |
| curve-channels | JPEG sRGB | 404×236 | 0.0232 | 0.4879 | — | pass |
| curve-channels | TIFF8 sRGB | 404×236 | 0.0232 | 0.4879 | — | pass |
| curve-channels | TIFF16 sRGB | 404×236 | 0.0196 | 0.0933 | — | pass |
| curve-channels | JPEG displayP3 | 404×236 | 0.0317 | 0.6140 | — | pass |
| curve-channels | TIFF8 displayP3 | 404×236 | 0.0317 | 0.6140 | — | pass |
| curve-channels | TIFF16 displayP3 | 404×236 | 0.0211 | 0.0952 | — | pass |
| curve-channels | JPEG adobeRGB1998 | 404×236 | 0.0363 | 0.6386 | — | pass |
| curve-channels | TIFF8 adobeRGB1998 | 404×236 | 0.0363 | 0.6386 | — | pass |
| curve-channels | TIFF16 adobeRGB1998 | 404×236 | 0.0239 | 0.0993 | — | pass |
| curve-two-greys | preview | 480×320 | 0.0189 | 0.5314 | 0.1807 | pass |
| curve-two-greys | preview thumb | 240×160 | 0.1249 | 0.9485 | — | pass |
| curve-two-greys | detail | 279×164 | 0.0242 | 0.4657 | — | pass |
| curve-two-greys | thumb | 240×160 | 0.0205 | 0.5408 | — | pass |
| curve-two-greys | JPEG sRGB | 480×320 | 0.0171 | 0.4920 | — | pass |
| curve-two-greys | TIFF8 sRGB | 480×320 | 0.0171 | 0.4920 | — | pass |
| curve-two-greys | TIFF16 sRGB | 480×320 | 0.0125 | 0.0864 | — | pass |
| curve-two-greys | JPEG displayP3 | 480×320 | 0.0189 | 0.5314 | — | pass |
| curve-two-greys | TIFF8 displayP3 | 480×320 | 0.0189 | 0.5314 | — | pass |
| curve-two-greys | TIFF16 displayP3 | 480×320 | 0.0137 | 0.0915 | — | pass |
| curve-two-greys | JPEG adobeRGB1998 | 480×320 | 0.0238 | 0.6067 | — | pass |
| curve-two-greys | TIFF8 adobeRGB1998 | 480×320 | 0.0238 | 0.6067 | — | pass |
| curve-two-greys | TIFF16 adobeRGB1998 | 480×320 | 0.0185 | 0.0952 | — | pass |
| curve-mono | preview | 480×320 | 0.0563 | 0.9779 | 0.2051 | pass |
| curve-mono | preview thumb | 240×160 | 0.2120 | 1.2322 | — | pass |
| curve-mono | detail | 279×164 | 0.0924 | 0.9892 | — | pass |
| curve-mono | thumb | 240×160 | 0.1262 | 1.3489 | — | pass |
| curve-mono | JPEG sRGB | 480×320 | 0.0494 | 0.8236 | — | pass |
| curve-mono | TIFF8 sRGB | 480×320 | 0.0494 | 0.8236 | — | pass |
| curve-mono | TIFF16 sRGB | 480×320 | 0.0088 | 0.0546 | — | pass |
| curve-mono | JPEG displayP3 | 480×320 | 0.0563 | 0.9779 | — | pass |
| curve-mono | TIFF8 displayP3 | 480×320 | 0.0563 | 0.9779 | — | pass |
| curve-mono | TIFF16 displayP3 | 480×320 | 0.0091 | 0.0547 | — | pass |
| curve-mono | JPEG adobeRGB1998 | 480×320 | 0.0588 | 0.9792 | — | pass |
| curve-mono | TIFF8 adobeRGB1998 | 480×320 | 0.0588 | 0.9792 | — | pass |
| curve-mono | TIFF16 adobeRGB1998 | 480×320 | 0.0122 | 0.0527 | — | pass |
| paper-grade | preview | 480×320 | 0.0470 | 0.9931 | 0.2197 | pass |
| paper-grade | preview thumb | 240×160 | 0.1571 | 1.0870 | — | pass |
| paper-grade | detail | 279×164 | 0.0705 | 0.9931 | — | pass |
| paper-grade | thumb | 240×160 | 0.1252 | 1.0140 | — | pass |
| paper-grade | JPEG sRGB | 480×320 | 0.0406 | 0.8399 | — | pass |
| paper-grade | TIFF8 sRGB | 480×320 | 0.0406 | 0.8399 | — | pass |
| paper-grade | TIFF16 sRGB | 480×320 | 0.0074 | 0.0610 | — | pass |
| paper-grade | JPEG displayP3 | 480×320 | 0.0470 | 0.9931 | — | pass |
| paper-grade | TIFF8 displayP3 | 480×320 | 0.0470 | 0.9931 | — | pass |
| paper-grade | TIFF16 displayP3 | 480×320 | 0.0076 | 0.0609 | — | pass |
| paper-grade | JPEG adobeRGB1998 | 480×320 | 0.0490 | 0.9818 | — | pass |
| paper-grade | TIFF8 adobeRGB1998 | 480×320 | 0.0490 | 0.9818 | — | pass |
| paper-grade | TIFF16 adobeRGB1998 | 480×320 | 0.0107 | 0.0573 | — | pass |
| split-grade | preview | 480×320 | 0.0104 | 0.3180 | 0.3320 | pass |
| split-grade | preview thumb | 240×160 | 0.0556 | 0.3960 | — | pass |
| split-grade | detail | 279×164 | 0.0199 | 0.3371 | — | pass |
| split-grade | thumb | 240×160 | 0.0807 | 1.3225 | — | pass |
| split-grade | JPEG sRGB | 480×320 | 0.0104 | 0.3180 | — | pass |
| split-grade | TIFF8 sRGB | 480×320 | 0.0104 | 0.3180 | — | pass |
| split-grade | TIFF16 sRGB | 480×320 | 0.0102 | 0.0739 | — | pass |
| split-grade | JPEG displayP3 | 480×320 | 0.0104 | 0.3180 | — | pass |
| split-grade | TIFF8 displayP3 | 480×320 | 0.0104 | 0.3180 | — | pass |
| split-grade | TIFF16 displayP3 | 480×320 | 0.0103 | 0.0739 | — | pass |
| split-grade | JPEG adobeRGB1998 | 480×320 | 0.0102 | 0.3341 | — | pass |
| split-grade | TIFF8 adobeRGB1998 | 480×320 | 0.0102 | 0.3341 | — | pass |
| split-grade | TIFF16 adobeRGB1998 | 480×320 | 0.0127 | 0.0690 | — | pass |
| chroma-noise | preview | 480×320 | 0.0171 | 0.5672 | 0.1880 | pass |
| chroma-noise | preview thumb | 240×160 | 0.1223 | 1.0656 | — | pass |
| chroma-noise | detail | 279×164 | 0.0185 | 0.4126 | — | pass |
| chroma-noise | thumb | 240×160 | 0.1508 | 1.1655 | — | pass |
| chroma-noise | JPEG sRGB | 480×320 | 0.0122 | 0.4384 | — | pass |
| chroma-noise | TIFF8 sRGB | 480×320 | 0.0122 | 0.4384 | — | pass |
| chroma-noise | TIFF16 sRGB | 480×320 | 0.0076 | 0.0566 | — | pass |
| chroma-noise | JPEG displayP3 | 480×320 | 0.0171 | 0.5672 | — | pass |
| chroma-noise | TIFF8 displayP3 | 480×320 | 0.0171 | 0.5672 | — | pass |
| chroma-noise | TIFF16 displayP3 | 480×320 | 0.0091 | 0.0622 | — | pass |
| chroma-noise | JPEG adobeRGB1998 | 480×320 | 0.0197 | 0.5605 | — | pass |
| chroma-noise | TIFF8 adobeRGB1998 | 480×320 | 0.0197 | 0.5605 | — | pass |
| chroma-noise | TIFF16 adobeRGB1998 | 480×320 | 0.0141 | 0.0668 | — | pass |
| paper-soft | preview | 480×320 | 0.0169 | 0.5164 | 0.1904 | pass |
| paper-soft | preview thumb | 240×160 | 0.1216 | 1.0185 | — | pass |
| paper-soft | detail | 279×164 | 0.0202 | 0.4361 | — | pass |
| paper-soft | thumb | 240×160 | 0.0166 | 0.4915 | — | pass |
| paper-soft | JPEG sRGB | 480×320 | 0.0113 | 0.3939 | — | pass |
| paper-soft | TIFF8 sRGB | 480×320 | 0.0113 | 0.3939 | — | pass |
| paper-soft | TIFF16 sRGB | 480×320 | 0.0093 | 0.0670 | — | pass |
| paper-soft | JPEG displayP3 | 480×320 | 0.0169 | 0.5164 | — | pass |
| paper-soft | TIFF8 displayP3 | 480×320 | 0.0169 | 0.5164 | — | pass |
| paper-soft | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0728 | — | pass |
| paper-soft | JPEG adobeRGB1998 | 480×320 | 0.0204 | 0.5597 | — | pass |
| paper-soft | TIFF8 adobeRGB1998 | 480×320 | 0.0204 | 0.5597 | — | pass |
| paper-soft | TIFF16 adobeRGB1998 | 480×320 | 0.0162 | 0.0771 | — | pass |
| paper-contrasty | preview | 480×320 | 0.0180 | 0.5040 | 0.3638 | pass |
| paper-contrasty | preview thumb | 240×160 | 0.1270 | 1.0132 | — | pass |
| paper-contrasty | detail | 279×164 | 0.0211 | 0.4122 | — | pass |
| paper-contrasty | thumb | 240×160 | 0.0177 | 0.4970 | — | pass |
| paper-contrasty | JPEG sRGB | 480×320 | 0.0141 | 0.4596 | — | pass |
| paper-contrasty | TIFF8 sRGB | 480×320 | 0.0141 | 0.4596 | — | pass |
| paper-contrasty | TIFF16 sRGB | 480×320 | 0.0090 | 0.0676 | — | pass |
| paper-contrasty | JPEG displayP3 | 480×320 | 0.0180 | 0.5040 | — | pass |
| paper-contrasty | TIFF8 displayP3 | 480×320 | 0.0180 | 0.5040 | — | pass |
| paper-contrasty | TIFF16 displayP3 | 480×320 | 0.0118 | 0.0730 | — | pass |
| paper-contrasty | JPEG adobeRGB1998 | 480×320 | 0.0245 | 0.6225 | — | pass |
| paper-contrasty | TIFF8 adobeRGB1998 | 480×320 | 0.0245 | 0.6225 | — | pass |
| paper-contrasty | TIFF16 adobeRGB1998 | 480×320 | 0.0165 | 0.0784 | — | pass |
| roll-off | preview | 480×320 | 0.0210 | 0.6114 | 0.2759 | pass |
| roll-off | preview thumb | 240×160 | 0.1617 | 1.0246 | — | pass |
| roll-off | detail | 279×164 | 0.0238 | 0.5801 | — | pass |
| roll-off | thumb | 240×160 | 0.0177 | 0.5917 | — | pass |
| roll-off | JPEG sRGB | 480×320 | 0.0170 | 0.5035 | — | pass |
| roll-off | TIFF8 sRGB | 480×320 | 0.0170 | 0.5035 | — | pass |
| roll-off | TIFF16 sRGB | 480×320 | 0.0106 | 0.0580 | — | pass |
| roll-off | JPEG displayP3 | 480×320 | 0.0210 | 0.6114 | — | pass |
| roll-off | TIFF8 displayP3 | 480×320 | 0.0210 | 0.6114 | — | pass |
| roll-off | TIFF16 displayP3 | 480×320 | 0.0109 | 0.0582 | — | pass |
| roll-off | JPEG adobeRGB1998 | 480×320 | 0.0244 | 0.6256 | — | pass |
| roll-off | TIFF8 adobeRGB1998 | 480×320 | 0.0244 | 0.6256 | — | pass |
| roll-off | TIFF16 adobeRGB1998 | 480×320 | 0.0156 | 0.0591 | — | pass |
| eight-colour | preview | 480×320 | 0.0214 | 0.5310 | 0.2100 | pass |
| eight-colour | preview thumb | 240×160 | 0.1143 | 1.0276 | — | pass |
| eight-colour | detail | 279×164 | 0.0312 | 0.4717 | — | pass |
| eight-colour | thumb | 240×160 | 0.0241 | 0.5901 | — | pass |
| eight-colour | JPEG sRGB | 480×320 | 0.0194 | 0.4799 | — | pass |
| eight-colour | TIFF8 sRGB | 480×320 | 0.0194 | 0.4799 | — | pass |
| eight-colour | TIFF16 sRGB | 480×320 | 0.0131 | 0.0970 | — | pass |
| eight-colour | JPEG displayP3 | 480×320 | 0.0214 | 0.5310 | — | pass |
| eight-colour | TIFF8 displayP3 | 480×320 | 0.0214 | 0.5310 | — | pass |
| eight-colour | TIFF16 displayP3 | 480×320 | 0.0139 | 0.0995 | — | pass |
| eight-colour | JPEG adobeRGB1998 | 480×320 | 0.0256 | 0.5544 | — | pass |
| eight-colour | TIFF8 adobeRGB1998 | 480×320 | 0.0256 | 0.5544 | — | pass |
| eight-colour | TIFF16 adobeRGB1998 | 480×320 | 0.0186 | 0.1056 | — | pass |
| paused-groups | preview | 480×320 | 0.0012 | 0.0000 | 0.3076 | pass |
| paused-groups | preview thumb | 240×160 | 0.1118 | 0.9604 | — | pass |
| paused-groups | detail | 279×164 | 0.0021 | 0.0556 | — | pass |
| paused-groups | thumb | 240×160 | 0.0012 | 0.0000 | — | pass |
| paused-groups | JPEG sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| paused-groups | TIFF8 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| paused-groups | TIFF16 sRGB | 480×320 | 0.0000 | 0.0000 | — | pass |
| paused-groups | JPEG displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| paused-groups | TIFF8 displayP3 | 480×320 | 0.0012 | 0.0000 | — | pass |
| paused-groups | TIFF16 displayP3 | 480×320 | 0.0012 | 0.0051 | — | pass |
| paused-groups | JPEG adobeRGB1998 | 480×320 | 0.0127 | 0.4238 | — | pass |
| paused-groups | TIFF8 adobeRGB1998 | 480×320 | 0.0127 | 0.4238 | — | pass |
| paused-groups | TIFF16 adobeRGB1998 | 480×320 | 0.0085 | 0.0151 | — | pass |
| transparent | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| transparent | preview thumb | 240×160 | 0.1158 | 0.9612 | — | pass |
| transparent | detail | 279×164 | 0.0194 | 0.4274 | — | pass |
| transparent | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| transparent | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| transparent | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| transparent | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| transparent | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| transparent | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| transparent | TIFF16 displayP3 | 480×320 | 0.0105 | 0.0719 | — | pass |
| transparent | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| transparent | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| transparent | TIFF16 adobeRGB1998 | 480×320 | 0.0155 | 0.0769 | — | pass |
| straighten | preview | 414×276 | 0.0222 | 0.5927 | 0.1270 | pass |
| straighten | preview thumb | 240×160 | 0.0347 | 0.6399 | — | pass |
| straighten | detail | 241×142 | 0.0174 | 0.4040 | — | pass |
| straighten | thumb | 240×160 | 0.0221 | 0.5953 | — | pass |
| straighten | JPEG sRGB | 414×276 | 0.0191 | 0.5301 | — | pass |
| straighten | TIFF8 sRGB | 414×276 | 0.0191 | 0.5301 | — | pass |
| straighten | TIFF16 sRGB | 414×276 | 0.0124 | 0.0733 | — | pass |
| straighten | JPEG displayP3 | 414×276 | 0.0222 | 0.5927 | — | pass |
| straighten | TIFF8 displayP3 | 414×276 | 0.0222 | 0.5927 | — | pass |
| straighten | TIFF16 displayP3 | 414×276 | 0.0140 | 0.0809 | — | pass |
| straighten | JPEG adobeRGB1998 | 414×276 | 0.0278 | 0.6207 | — | pass |
| straighten | TIFF8 adobeRGB1998 | 414×276 | 0.0278 | 0.6207 | — | pass |
| straighten | TIFF16 adobeRGB1998 | 414×276 | 0.0179 | 0.0853 | — | pass |
| keystone | preview | 404×269 | 0.0226 | 0.6003 | 0.1270 | pass |
| keystone | preview thumb | 240×160 | 0.0366 | 0.6631 | — | pass |
| keystone | detail | 235×138 | 0.0215 | 0.4973 | — | pass |
| keystone | thumb | 240×160 | 0.0227 | 0.5984 | — | pass |
| keystone | JPEG sRGB | 404×269 | 0.0196 | 0.5347 | — | pass |
| keystone | TIFF8 sRGB | 404×269 | 0.0196 | 0.5347 | — | pass |
| keystone | TIFF16 sRGB | 404×269 | 0.0127 | 0.0730 | — | pass |
| keystone | JPEG displayP3 | 404×269 | 0.0226 | 0.6003 | — | pass |
| keystone | TIFF8 displayP3 | 404×269 | 0.0226 | 0.6003 | — | pass |
| keystone | TIFF16 displayP3 | 404×269 | 0.0142 | 0.0778 | — | pass |
| keystone | JPEG adobeRGB1998 | 404×269 | 0.0284 | 0.6312 | — | pass |
| keystone | TIFF8 adobeRGB1998 | 404×269 | 0.0284 | 0.6312 | — | pass |
| keystone | TIFF16 adobeRGB1998 | 404×269 | 0.0179 | 0.0818 | — | pass |
| rotate-0-flip | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| rotate-0-flip | preview thumb | 240×160 | 0.1224 | 1.0656 | — | pass |
| rotate-0-flip | detail | 279×164 | 0.0191 | 0.4170 | — | pass |
| rotate-0-flip | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| rotate-0-flip | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| rotate-0-flip | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| rotate-0-flip | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| rotate-0-flip | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| rotate-0-flip | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| rotate-0-flip | TIFF16 displayP3 | 480×320 | 0.0106 | 0.0719 | — | pass |
| rotate-0-flip | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| rotate-0-flip | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| rotate-0-flip | TIFF16 adobeRGB1998 | 480×320 | 0.0156 | 0.0769 | — | pass |
| rotate-0-hide | preview | 404×236 | 0.0284 | 0.6251 | 0.1196 | pass |
| rotate-0-hide | preview thumb | 240×141 | 0.0433 | 0.6396 | — | pass |
| rotate-0-hide | detail | 235×121 | 0.0159 | 0.3988 | — | pass |
| rotate-0-hide | thumb | 240×141 | 0.0245 | 0.6024 | — | pass |
| rotate-0-hide | JPEG sRGB | 404×236 | 0.0225 | 0.5387 | — | pass |
| rotate-0-hide | TIFF8 sRGB | 404×236 | 0.0225 | 0.5387 | — | pass |
| rotate-0-hide | TIFF16 sRGB | 404×236 | 0.0151 | 0.0754 | — | pass |
| rotate-0-hide | JPEG displayP3 | 404×236 | 0.0284 | 0.6251 | — | pass |
| rotate-0-hide | TIFF8 displayP3 | 404×236 | 0.0284 | 0.6251 | — | pass |
| rotate-0-hide | TIFF16 displayP3 | 404×236 | 0.0168 | 0.0810 | — | pass |
| rotate-0-hide | JPEG adobeRGB1998 | 404×236 | 0.0326 | 0.6417 | — | pass |
| rotate-0-hide | TIFF8 adobeRGB1998 | 404×236 | 0.0326 | 0.6417 | — | pass |
| rotate-0-hide | TIFF16 adobeRGB1998 | 404×236 | 0.0196 | 0.0874 | — | pass |
| rotate-1-flip | preview | 320×480 | 0.0176 | 0.5808 | 0.0684 | pass |
| rotate-1-flip | preview thumb | 160×240 | 0.1235 | 1.0656 | — | pass |
| rotate-1-flip | detail | 186×246 | 0.0237 | 0.5917 | — | pass |
| rotate-1-flip | thumb | 160×240 | 0.0162 | 0.5045 | — | pass |
| rotate-1-flip | JPEG sRGB | 320×480 | 0.0140 | 0.4677 | — | pass |
| rotate-1-flip | TIFF8 sRGB | 320×480 | 0.0140 | 0.4677 | — | pass |
| rotate-1-flip | TIFF16 sRGB | 320×480 | 0.0094 | 0.0676 | — | pass |
| rotate-1-flip | JPEG displayP3 | 320×480 | 0.0176 | 0.5808 | — | pass |
| rotate-1-flip | TIFF8 displayP3 | 320×480 | 0.0176 | 0.5808 | — | pass |
| rotate-1-flip | TIFF16 displayP3 | 320×480 | 0.0106 | 0.0719 | — | pass |
| rotate-1-flip | JPEG adobeRGB1998 | 320×480 | 0.0202 | 0.5655 | — | pass |
| rotate-1-flip | TIFF8 adobeRGB1998 | 320×480 | 0.0202 | 0.5655 | — | pass |
| rotate-1-flip | TIFF16 adobeRGB1998 | 320×480 | 0.0156 | 0.0769 | — | pass |
| rotate-1-hide | preview | 236×404 | 0.0284 | 0.6251 | 0.2100 | pass |
| rotate-1-hide | preview thumb | 141×240 | 0.0433 | 0.6396 | — | pass |
| rotate-1-hide | detail | 137×207 | 0.0159 | 0.3822 | — | pass |
| rotate-1-hide | thumb | 141×240 | 0.0245 | 0.6024 | — | pass |
| rotate-1-hide | JPEG sRGB | 236×404 | 0.0225 | 0.5387 | — | pass |
| rotate-1-hide | TIFF8 sRGB | 236×404 | 0.0225 | 0.5387 | — | pass |
| rotate-1-hide | TIFF16 sRGB | 236×404 | 0.0151 | 0.0754 | — | pass |
| rotate-1-hide | JPEG displayP3 | 236×404 | 0.0284 | 0.6251 | — | pass |
| rotate-1-hide | TIFF8 displayP3 | 236×404 | 0.0284 | 0.6251 | — | pass |
| rotate-1-hide | TIFF16 displayP3 | 236×404 | 0.0168 | 0.0810 | — | pass |
| rotate-1-hide | JPEG adobeRGB1998 | 236×404 | 0.0326 | 0.6417 | — | pass |
| rotate-1-hide | TIFF8 adobeRGB1998 | 236×404 | 0.0326 | 0.6417 | — | pass |
| rotate-1-hide | TIFF16 adobeRGB1998 | 236×404 | 0.0196 | 0.0874 | — | pass |
| rotate-2-flip | preview | 480×320 | 0.0176 | 0.5808 | 0.1880 | pass |
| rotate-2-flip | preview thumb | 240×160 | 0.1220 | 1.0656 | — | pass |
| rotate-2-flip | detail | 279×164 | 0.0170 | 0.4069 | — | pass |
| rotate-2-flip | thumb | 240×160 | 0.0162 | 0.5045 | — | pass |
| rotate-2-flip | JPEG sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| rotate-2-flip | TIFF8 sRGB | 480×320 | 0.0140 | 0.4677 | — | pass |
| rotate-2-flip | TIFF16 sRGB | 480×320 | 0.0094 | 0.0676 | — | pass |
| rotate-2-flip | JPEG displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| rotate-2-flip | TIFF8 displayP3 | 480×320 | 0.0176 | 0.5808 | — | pass |
| rotate-2-flip | TIFF16 displayP3 | 480×320 | 0.0106 | 0.0719 | — | pass |
| rotate-2-flip | JPEG adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| rotate-2-flip | TIFF8 adobeRGB1998 | 480×320 | 0.0202 | 0.5655 | — | pass |
| rotate-2-flip | TIFF16 adobeRGB1998 | 480×320 | 0.0156 | 0.0769 | — | pass |
| rotate-2-hide | preview | 404×236 | 0.0284 | 0.6251 | 0.1196 | pass |
| rotate-2-hide | preview thumb | 240×141 | 0.0430 | 0.6320 | — | pass |
| rotate-2-hide | detail | 235×121 | 0.0144 | 0.3484 | — | pass |
| rotate-2-hide | thumb | 240×141 | 0.0247 | 0.6102 | — | pass |
| rotate-2-hide | JPEG sRGB | 404×236 | 0.0225 | 0.5387 | — | pass |
| rotate-2-hide | TIFF8 sRGB | 404×236 | 0.0225 | 0.5387 | — | pass |
| rotate-2-hide | TIFF16 sRGB | 404×236 | 0.0151 | 0.0754 | — | pass |
| rotate-2-hide | JPEG displayP3 | 404×236 | 0.0284 | 0.6251 | — | pass |
| rotate-2-hide | TIFF8 displayP3 | 404×236 | 0.0284 | 0.6251 | — | pass |
| rotate-2-hide | TIFF16 displayP3 | 404×236 | 0.0168 | 0.0810 | — | pass |
| rotate-2-hide | JPEG adobeRGB1998 | 404×236 | 0.0326 | 0.6417 | — | pass |
| rotate-2-hide | TIFF8 adobeRGB1998 | 404×236 | 0.0326 | 0.6417 | — | pass |
| rotate-2-hide | TIFF16 adobeRGB1998 | 404×236 | 0.0196 | 0.0874 | — | pass |
| rotate-3-flip | preview | 320×480 | 0.0176 | 0.5808 | 0.0684 | pass |
| rotate-3-flip | preview thumb | 160×240 | 0.1232 | 1.0656 | — | pass |
| rotate-3-flip | detail | 186×246 | 0.0174 | 0.4080 | — | pass |
| rotate-3-flip | thumb | 160×240 | 0.0162 | 0.5045 | — | pass |
| rotate-3-flip | JPEG sRGB | 320×480 | 0.0140 | 0.4677 | — | pass |
| rotate-3-flip | TIFF8 sRGB | 320×480 | 0.0140 | 0.4677 | — | pass |
| rotate-3-flip | TIFF16 sRGB | 320×480 | 0.0094 | 0.0676 | — | pass |
| rotate-3-flip | JPEG displayP3 | 320×480 | 0.0176 | 0.5808 | — | pass |
| rotate-3-flip | TIFF8 displayP3 | 320×480 | 0.0176 | 0.5808 | — | pass |
| rotate-3-flip | TIFF16 displayP3 | 320×480 | 0.0106 | 0.0719 | — | pass |
| rotate-3-flip | JPEG adobeRGB1998 | 320×480 | 0.0202 | 0.5655 | — | pass |
| rotate-3-flip | TIFF8 adobeRGB1998 | 320×480 | 0.0202 | 0.5655 | — | pass |
| rotate-3-flip | TIFF16 adobeRGB1998 | 320×480 | 0.0156 | 0.0769 | — | pass |
| rotate-3-hide | preview | 236×404 | 0.0284 | 0.6251 | 0.2100 | pass |
| rotate-3-hide | preview thumb | 141×240 | 0.0430 | 0.6320 | — | pass |
| rotate-3-hide | detail | 137×207 | 0.0176 | 0.4178 | — | pass |
| rotate-3-hide | thumb | 141×240 | 0.0247 | 0.6102 | — | pass |
| rotate-3-hide | JPEG sRGB | 236×404 | 0.0225 | 0.5387 | — | pass |
| rotate-3-hide | TIFF8 sRGB | 236×404 | 0.0225 | 0.5387 | — | pass |
| rotate-3-hide | TIFF16 sRGB | 236×404 | 0.0151 | 0.0754 | — | pass |
| rotate-3-hide | JPEG displayP3 | 236×404 | 0.0284 | 0.6251 | — | pass |
| rotate-3-hide | TIFF8 displayP3 | 236×404 | 0.0284 | 0.6251 | — | pass |
| rotate-3-hide | TIFF16 displayP3 | 236×404 | 0.0168 | 0.0810 | — | pass |
| rotate-3-hide | JPEG adobeRGB1998 | 236×404 | 0.0326 | 0.6417 | — | pass |
| rotate-3-hide | TIFF8 adobeRGB1998 | 236×404 | 0.0326 | 0.6417 | — | pass |
| rotate-3-hide | TIFF16 adobeRGB1998 | 236×404 | 0.0196 | 0.0874 | — | pass |
| crop-original | preview | 283×165 | 0.0187 | 0.4205 | 0.1147 | pass |
| crop-original | preview thumb | 240×140 | 0.0292 | 0.4796 | — | pass |
| crop-original | detail | 165×85 | 0.0142 | 0.3681 | — | pass |
| crop-original | thumb | 240×140 | 0.0182 | 0.4084 | — | pass |
| crop-original | JPEG sRGB | 283×165 | 0.0149 | 0.3904 | — | pass |
| crop-original | TIFF8 sRGB | 283×165 | 0.0149 | 0.3904 | — | pass |
| crop-original | TIFF16 sRGB | 283×165 | 0.0124 | 0.0543 | — | pass |
| crop-original | JPEG displayP3 | 283×165 | 0.0187 | 0.4205 | — | pass |
| crop-original | TIFF8 displayP3 | 283×165 | 0.0187 | 0.4205 | — | pass |
| crop-original | TIFF16 displayP3 | 283×165 | 0.0133 | 0.0589 | — | pass |
| crop-original | JPEG adobeRGB1998 | 283×165 | 0.0213 | 0.4762 | — | pass |
| crop-original | TIFF8 adobeRGB1998 | 283×165 | 0.0213 | 0.4762 | — | pass |
| crop-original | TIFF16 adobeRGB1998 | 283×165 | 0.0144 | 0.0611 | — | pass |
| crop-ratio3x2 | preview | 255×170 | 0.0187 | 0.4161 | 0.0757 | pass |
| crop-ratio3x2 | preview thumb | 240×160 | 0.0266 | 0.4689 | — | pass |
| crop-ratio3x2 | detail | 149×88 | 0.0155 | 0.3777 | — | pass |
| crop-ratio3x2 | thumb | 240×160 | 0.0195 | 0.4455 | — | pass |
| crop-ratio3x2 | JPEG sRGB | 255×170 | 0.0149 | 0.3954 | — | pass |
| crop-ratio3x2 | TIFF8 sRGB | 255×170 | 0.0149 | 0.3954 | — | pass |
| crop-ratio3x2 | TIFF16 sRGB | 255×170 | 0.0124 | 0.0558 | — | pass |
| crop-ratio3x2 | JPEG displayP3 | 255×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio3x2 | TIFF8 displayP3 | 255×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio3x2 | TIFF16 displayP3 | 255×170 | 0.0134 | 0.0595 | — | pass |
| crop-ratio3x2 | JPEG adobeRGB1998 | 255×170 | 0.0214 | 0.4841 | — | pass |
| crop-ratio3x2 | TIFF8 adobeRGB1998 | 255×170 | 0.0214 | 0.4841 | — | pass |
| crop-ratio3x2 | TIFF16 adobeRGB1998 | 255×170 | 0.0143 | 0.0612 | — | pass |
| crop-ratio4x3 | preview | 226×170 | 0.0187 | 0.4161 | 0.2563 | pass |
| crop-ratio4x3 | preview thumb | 226×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio4x3 | detail | 132×88 | 0.0157 | 0.3825 | — | pass |
| crop-ratio4x3 | thumb | 226×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio4x3 | JPEG sRGB | 226×170 | 0.0151 | 0.3995 | — | pass |
| crop-ratio4x3 | TIFF8 sRGB | 226×170 | 0.0151 | 0.3995 | — | pass |
| crop-ratio4x3 | TIFF16 sRGB | 226×170 | 0.0124 | 0.0567 | — | pass |
| crop-ratio4x3 | JPEG displayP3 | 226×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio4x3 | TIFF8 displayP3 | 226×170 | 0.0187 | 0.4161 | — | pass |
| crop-ratio4x3 | TIFF16 displayP3 | 226×170 | 0.0134 | 0.0600 | — | pass |
| crop-ratio4x3 | JPEG adobeRGB1998 | 226×170 | 0.0216 | 0.4923 | — | pass |
| crop-ratio4x3 | TIFF8 adobeRGB1998 | 226×170 | 0.0216 | 0.4923 | — | pass |
| crop-ratio4x3 | TIFF16 adobeRGB1998 | 226×170 | 0.0143 | 0.0616 | — | pass |
| crop-ratio5x4 | preview | 212×170 | 0.0188 | 0.4224 | 0.2930 | pass |
| crop-ratio5x4 | preview thumb | 212×170 | 0.0188 | 0.4224 | — | pass |
| crop-ratio5x4 | detail | 123×88 | 0.0155 | 0.3532 | — | pass |
| crop-ratio5x4 | thumb | 212×170 | 0.0188 | 0.4224 | — | pass |
| crop-ratio5x4 | JPEG sRGB | 212×170 | 0.0152 | 0.4035 | — | pass |
| crop-ratio5x4 | TIFF8 sRGB | 212×170 | 0.0152 | 0.4035 | — | pass |
| crop-ratio5x4 | TIFF16 sRGB | 212×170 | 0.0125 | 0.0570 | — | pass |
| crop-ratio5x4 | JPEG displayP3 | 212×170 | 0.0188 | 0.4224 | — | pass |
| crop-ratio5x4 | TIFF8 displayP3 | 212×170 | 0.0188 | 0.4224 | — | pass |
| crop-ratio5x4 | TIFF16 displayP3 | 212×170 | 0.0136 | 0.0602 | — | pass |
| crop-ratio5x4 | JPEG adobeRGB1998 | 212×170 | 0.0217 | 0.4946 | — | pass |
| crop-ratio5x4 | TIFF8 adobeRGB1998 | 212×170 | 0.0217 | 0.4946 | — | pass |
| crop-ratio5x4 | TIFF16 adobeRGB1998 | 212×170 | 0.0145 | 0.0619 | — | pass |
| crop-square | preview | 170×170 | 0.0197 | 0.4274 | 0.2563 | pass |
| crop-square | preview thumb | 170×170 | 0.0197 | 0.4274 | — | pass |
| crop-square | detail | 100×88 | 0.0153 | 0.3511 | — | pass |
| crop-square | thumb | 170×170 | 0.0197 | 0.4274 | — | pass |
| crop-square | JPEG sRGB | 170×170 | 0.0160 | 0.4113 | — | pass |
| crop-square | TIFF8 sRGB | 170×170 | 0.0160 | 0.4113 | — | pass |
| crop-square | TIFF16 sRGB | 170×170 | 0.0130 | 0.0586 | — | pass |
| crop-square | JPEG displayP3 | 170×170 | 0.0197 | 0.4274 | — | pass |
| crop-square | TIFF8 displayP3 | 170×170 | 0.0197 | 0.4274 | — | pass |
| crop-square | TIFF16 displayP3 | 170×170 | 0.0142 | 0.0609 | — | pass |
| crop-square | JPEG adobeRGB1998 | 170×170 | 0.0229 | 0.5182 | — | pass |
| crop-square | TIFF8 adobeRGB1998 | 170×170 | 0.0229 | 0.5182 | — | pass |
| crop-square | TIFF16 adobeRGB1998 | 170×170 | 0.0151 | 0.0628 | — | pass |
| crop-ratio16x9 | preview | 283×159 | 0.0181 | 0.4133 | 0.2124 | pass |
| crop-ratio16x9 | preview thumb | 240×135 | 0.0270 | 0.4546 | — | pass |
| crop-ratio16x9 | detail | 165×82 | 0.0137 | 0.3662 | — | pass |
| crop-ratio16x9 | thumb | 240×135 | 0.0209 | 0.4270 | — | pass |
| crop-ratio16x9 | JPEG sRGB | 283×159 | 0.0145 | 0.3855 | — | pass |
| crop-ratio16x9 | TIFF8 sRGB | 283×159 | 0.0145 | 0.3855 | — | pass |
| crop-ratio16x9 | TIFF16 sRGB | 283×159 | 0.0120 | 0.0535 | — | pass |
| crop-ratio16x9 | JPEG displayP3 | 283×159 | 0.0181 | 0.4133 | — | pass |
| crop-ratio16x9 | TIFF8 displayP3 | 283×159 | 0.0181 | 0.4133 | — | pass |
| crop-ratio16x9 | TIFF16 displayP3 | 283×159 | 0.0130 | 0.0573 | — | pass |
| crop-ratio16x9 | JPEG adobeRGB1998 | 283×159 | 0.0203 | 0.4543 | — | pass |
| crop-ratio16x9 | TIFF8 adobeRGB1998 | 283×159 | 0.0203 | 0.4543 | — | pass |
| crop-ratio16x9 | TIFF16 adobeRGB1998 | 283×159 | 0.0140 | 0.0597 | — | pass |
| crop-ratio6x7 | preview | 198×170 | 0.0191 | 0.4229 | 0.2490 | pass |
| crop-ratio6x7 | preview thumb | 198×170 | 0.0191 | 0.4229 | — | pass |
| crop-ratio6x7 | detail | 116×88 | 0.0156 | 0.3532 | — | pass |
| crop-ratio6x7 | thumb | 198×170 | 0.0191 | 0.4229 | — | pass |
| crop-ratio6x7 | JPEG sRGB | 198×170 | 0.0154 | 0.4094 | — | pass |
| crop-ratio6x7 | TIFF8 sRGB | 198×170 | 0.0154 | 0.4094 | — | pass |
| crop-ratio6x7 | TIFF16 sRGB | 198×170 | 0.0127 | 0.0576 | — | pass |
| crop-ratio6x7 | JPEG displayP3 | 198×170 | 0.0191 | 0.4229 | — | pass |
| crop-ratio6x7 | TIFF8 displayP3 | 198×170 | 0.0191 | 0.4229 | — | pass |
| crop-ratio6x7 | TIFF16 displayP3 | 198×170 | 0.0137 | 0.0604 | — | pass |
| crop-ratio6x7 | JPEG adobeRGB1998 | 198×170 | 0.0222 | 0.4981 | — | pass |
| crop-ratio6x7 | TIFF8 adobeRGB1998 | 198×170 | 0.0222 | 0.4981 | — | pass |
| crop-ratio6x7 | TIFF16 adobeRGB1998 | 198×170 | 0.0147 | 0.0623 | — | pass |
| crop-free | preview | 283×170 | 0.0190 | 0.4215 | 0.0806 | pass |
| crop-free | preview thumb | 240×145 | 0.0314 | 0.4756 | — | pass |
| crop-free | detail | 165×88 | 0.0151 | 0.3721 | — | pass |
| crop-free | thumb | 240×145 | 0.0180 | 0.4276 | — | pass |
| crop-free | JPEG sRGB | 283×170 | 0.0151 | 0.3980 | — | pass |
| crop-free | TIFF8 sRGB | 283×170 | 0.0151 | 0.3980 | — | pass |
| crop-free | TIFF16 sRGB | 283×170 | 0.0126 | 0.0551 | — | pass |
| crop-free | JPEG displayP3 | 283×170 | 0.0190 | 0.4215 | — | pass |
| crop-free | TIFF8 displayP3 | 283×170 | 0.0190 | 0.4215 | — | pass |
| crop-free | TIFF16 displayP3 | 283×170 | 0.0135 | 0.0593 | — | pass |
| crop-free | JPEG adobeRGB1998 | 283×170 | 0.0220 | 0.4899 | — | pass |
| crop-free | TIFF8 adobeRGB1998 | 283×170 | 0.0220 | 0.4899 | — | pass |
| crop-free | TIFF16 adobeRGB1998 | 283×170 | 0.0148 | 0.0614 | — | pass |
| crop-paperA | preview | 240×170 | 0.0187 | 0.4152 | 0.2563 | pass |
| crop-paperA | preview thumb | 240×170 | 0.0187 | 0.4152 | — | pass |
| crop-paperA | detail | 140×88 | 0.0157 | 0.3843 | — | pass |
| crop-paperA | thumb | 240×170 | 0.0187 | 0.4152 | — | pass |
| crop-paperA | JPEG sRGB | 240×170 | 0.0150 | 0.3968 | — | pass |
| crop-paperA | TIFF8 sRGB | 240×170 | 0.0150 | 0.3968 | — | pass |
| crop-paperA | TIFF16 sRGB | 240×170 | 0.0124 | 0.0562 | — | pass |
| crop-paperA | JPEG displayP3 | 240×170 | 0.0187 | 0.4152 | — | pass |
| crop-paperA | TIFF8 displayP3 | 240×170 | 0.0187 | 0.4152 | — | pass |
| crop-paperA | TIFF16 displayP3 | 240×170 | 0.0133 | 0.0596 | — | pass |
| crop-paperA | JPEG adobeRGB1998 | 240×170 | 0.0214 | 0.4848 | — | pass |
| crop-paperA | TIFF8 adobeRGB1998 | 240×170 | 0.0214 | 0.4848 | — | pass |
| crop-paperA | TIFF16 adobeRGB1998 | 240×170 | 0.0142 | 0.0613 | — | pass |
| crop-film645 | preview | 229×170 | 0.0187 | 0.4161 | 0.2612 | pass |
| crop-film645 | preview thumb | 229×170 | 0.0187 | 0.4161 | — | pass |
| crop-film645 | detail | 134×88 | 0.0157 | 0.3825 | — | pass |
| crop-film645 | thumb | 229×170 | 0.0187 | 0.4161 | — | pass |
| crop-film645 | JPEG sRGB | 229×170 | 0.0151 | 0.3980 | — | pass |
| crop-film645 | TIFF8 sRGB | 229×170 | 0.0151 | 0.3980 | — | pass |
| crop-film645 | TIFF16 sRGB | 229×170 | 0.0124 | 0.0566 | — | pass |
| crop-film645 | JPEG displayP3 | 229×170 | 0.0187 | 0.4161 | — | pass |
| crop-film645 | TIFF8 displayP3 | 229×170 | 0.0187 | 0.4161 | — | pass |
| crop-film645 | TIFF16 displayP3 | 229×170 | 0.0134 | 0.0599 | — | pass |
| crop-film645 | JPEG adobeRGB1998 | 229×170 | 0.0216 | 0.4902 | — | pass |
| crop-film645 | TIFF8 adobeRGB1998 | 229×170 | 0.0216 | 0.4902 | — | pass |
| crop-film645 | TIFF16 adobeRGB1998 | 229×170 | 0.0143 | 0.0615 | — | pass |
| crop-film67 | preview | 211×170 | 0.0189 | 0.4223 | 0.2783 | pass |
| crop-film67 | preview thumb | 211×170 | 0.0189 | 0.4223 | — | pass |
| crop-film67 | detail | 124×88 | 0.0155 | 0.3532 | — | pass |
| crop-film67 | thumb | 211×170 | 0.0189 | 0.4223 | — | pass |
| crop-film67 | JPEG sRGB | 211×170 | 0.0153 | 0.4037 | — | pass |
| crop-film67 | TIFF8 sRGB | 211×170 | 0.0153 | 0.4037 | — | pass |
| crop-film67 | TIFF16 sRGB | 211×170 | 0.0125 | 0.0570 | — | pass |
| crop-film67 | JPEG displayP3 | 211×170 | 0.0189 | 0.4223 | — | pass |
| crop-film67 | TIFF8 displayP3 | 211×170 | 0.0189 | 0.4223 | — | pass |
| crop-film67 | TIFF16 displayP3 | 211×170 | 0.0136 | 0.0602 | — | pass |
| crop-film67 | JPEG adobeRGB1998 | 211×170 | 0.0218 | 0.4947 | — | pass |
| crop-film67 | TIFF8 adobeRGB1998 | 211×170 | 0.0218 | 0.4947 | — | pass |
| crop-film67 | TIFF16 adobeRGB1998 | 211×170 | 0.0145 | 0.0619 | — | pass |
| crop-film69 | preview | 249×170 | 0.0187 | 0.4161 | 0.2173 | pass |
| crop-film69 | preview thumb | 240×164 | 0.0323 | 0.5459 | — | pass |
| crop-film69 | detail | 145×88 | 0.0155 | 0.3820 | — | pass |
| crop-film69 | thumb | 240×164 | 0.0206 | 0.4553 | — | pass |
| crop-film69 | JPEG sRGB | 249×170 | 0.0149 | 0.3968 | — | pass |
| crop-film69 | TIFF8 sRGB | 249×170 | 0.0149 | 0.3968 | — | pass |
| crop-film69 | TIFF16 sRGB | 249×170 | 0.0124 | 0.0560 | — | pass |
| crop-film69 | JPEG displayP3 | 249×170 | 0.0187 | 0.4161 | — | pass |
| crop-film69 | TIFF8 displayP3 | 249×170 | 0.0187 | 0.4161 | — | pass |
| crop-film69 | TIFF16 displayP3 | 249×170 | 0.0134 | 0.0596 | — | pass |
| crop-film69 | JPEG adobeRGB1998 | 249×170 | 0.0215 | 0.4847 | — | pass |
| crop-film69 | TIFF8 adobeRGB1998 | 249×170 | 0.0215 | 0.4847 | — | pass |
| crop-film69 | TIFF16 adobeRGB1998 | 249×170 | 0.0142 | 0.0612 | — | pass |
| crop-film612 | preview | 283×141 | 0.0169 | 0.4047 | 0.4565 | pass |
| crop-film612 | preview thumb | 240×120 | 0.0260 | 0.4556 | — | pass |
| crop-film612 | detail | 165×73 | 0.0128 | 0.3580 | — | pass |
| crop-film612 | thumb | 240×120 | 0.0181 | 0.4252 | — | pass |
| crop-film612 | JPEG sRGB | 283×141 | 0.0137 | 0.3720 | — | pass |
| crop-film612 | TIFF8 sRGB | 283×141 | 0.0137 | 0.3720 | — | pass |
| crop-film612 | TIFF16 sRGB | 283×141 | 0.0115 | 0.0536 | — | pass |
| crop-film612 | JPEG displayP3 | 283×141 | 0.0169 | 0.4047 | — | pass |
| crop-film612 | TIFF8 displayP3 | 283×141 | 0.0169 | 0.4047 | — | pass |
| crop-film612 | TIFF16 displayP3 | 283×141 | 0.0125 | 0.0579 | — | pass |
| crop-film612 | JPEG adobeRGB1998 | 283×141 | 0.0178 | 0.4233 | — | pass |
| crop-film612 | TIFF8 adobeRGB1998 | 283×141 | 0.0178 | 0.4233 | — | pass |
| crop-film612 | TIFF16 adobeRGB1998 | 283×141 | 0.0132 | 0.0605 | — | pass |
| crop-film617 | preview | 283×94 | 0.0134 | 0.3444 | 0.3638 | pass |
| crop-film617 | preview thumb | 240×80 | 0.0237 | 0.3897 | — | pass |
| crop-film617 | detail | 165×49 | 0.0116 | 0.3573 | — | pass |
| crop-film617 | thumb | 240×80 | 0.0157 | 0.3622 | — | pass |
| crop-film617 | JPEG sRGB | 283×94 | 0.0107 | 0.3113 | — | pass |
| crop-film617 | TIFF8 sRGB | 283×94 | 0.0107 | 0.3113 | — | pass |
| crop-film617 | TIFF16 sRGB | 283×94 | 0.0093 | 0.0401 | — | pass |
| crop-film617 | JPEG displayP3 | 283×94 | 0.0134 | 0.3444 | — | pass |
| crop-film617 | TIFF8 displayP3 | 283×94 | 0.0134 | 0.3444 | — | pass |
| crop-film617 | TIFF16 displayP3 | 283×94 | 0.0107 | 0.0431 | — | pass |
| crop-film617 | JPEG adobeRGB1998 | 283×94 | 0.0142 | 0.3684 | — | pass |
| crop-film617 | TIFF8 adobeRGB1998 | 283×94 | 0.0142 | 0.3684 | — | pass |
| crop-film617 | TIFF16 adobeRGB1998 | 283×94 | 0.0111 | 0.0469 | — | pass |
| crop-xpan | preview | 283×105 | 0.0146 | 0.3628 | 0.3857 | pass |
| crop-xpan | preview thumb | 240×90 | 0.0239 | 0.3925 | — | pass |
| crop-xpan | detail | 165×54 | 0.0119 | 0.3530 | — | pass |
| crop-xpan | thumb | 240×90 | 0.0144 | 0.3522 | — | pass |
| crop-xpan | JPEG sRGB | 283×105 | 0.0113 | 0.3270 | — | pass |
| crop-xpan | TIFF8 sRGB | 283×105 | 0.0113 | 0.3270 | — | pass |
| crop-xpan | TIFF16 sRGB | 283×105 | 0.0101 | 0.0436 | — | pass |
| crop-xpan | JPEG displayP3 | 283×105 | 0.0146 | 0.3628 | — | pass |
| crop-xpan | TIFF8 displayP3 | 283×105 | 0.0146 | 0.3628 | — | pass |
| crop-xpan | TIFF16 displayP3 | 283×105 | 0.0113 | 0.0464 | — | pass |
| crop-xpan | JPEG adobeRGB1998 | 283×105 | 0.0152 | 0.3765 | — | pass |
| crop-xpan | TIFF8 adobeRGB1998 | 283×105 | 0.0152 | 0.3765 | — | pass |
| crop-xpan | TIFF16 adobeRGB1998 | 283×105 | 0.0118 | 0.0495 | — | pass |
| crop-wide56 | preview | 283×121 | 0.0162 | 0.3891 | 0.6030 | pass |
| crop-wide56 | preview thumb | 240×103 | 0.0246 | 0.4282 | — | pass |
| crop-wide56 | detail | 165×63 | 0.0122 | 0.3568 | — | pass |
| crop-wide56 | thumb | 240×103 | 0.0161 | 0.3939 | — | pass |
| crop-wide56 | JPEG sRGB | 283×121 | 0.0120 | 0.3529 | — | pass |
| crop-wide56 | TIFF8 sRGB | 283×121 | 0.0120 | 0.3529 | — | pass |
| crop-wide56 | TIFF16 sRGB | 283×121 | 0.0111 | 0.0497 | — | pass |
| crop-wide56 | JPEG displayP3 | 283×121 | 0.0162 | 0.3891 | — | pass |
| crop-wide56 | TIFF8 displayP3 | 283×121 | 0.0162 | 0.3891 | — | pass |
| crop-wide56 | TIFF16 displayP3 | 283×121 | 0.0124 | 0.0552 | — | pass |
| crop-wide56 | JPEG adobeRGB1998 | 283×121 | 0.0172 | 0.4117 | — | pass |
| crop-wide56 | TIFF8 adobeRGB1998 | 283×121 | 0.0172 | 0.4117 | — | pass |
| crop-wide56 | TIFF16 adobeRGB1998 | 283×121 | 0.0129 | 0.0574 | — | pass |
| masked-crop | preview | 282×424 | 0.0152 | 0.3707 | 0.0220 | pass |
| masked-crop | preview thumb | 160×240 | 0.0225 | 0.4765 | — | pass |
| masked-crop | detail | 165×217 | 0.0229 | 0.3991 | — | pass |
| masked-crop | thumb | 160×240 | 0.0209 | 0.5550 | — | pass |
| masked-crop | JPEG sRGB | 282×424 | 0.0128 | 0.3235 | — | pass |
| masked-crop | TIFF8 sRGB | 282×424 | 0.0128 | 0.3235 | — | pass |
| masked-crop | TIFF16 sRGB | 282×424 | 0.0130 | 0.0484 | — | pass |
| masked-crop | JPEG displayP3 | 282×424 | 0.0152 | 0.3707 | — | pass |
| masked-crop | TIFF8 displayP3 | 282×424 | 0.0152 | 0.3707 | — | pass |
| masked-crop | TIFF16 displayP3 | 282×424 | 0.0134 | 0.0525 | — | pass |
| masked-crop | JPEG adobeRGB1998 | 282×424 | 0.0151 | 0.3714 | — | pass |
| masked-crop | TIFF8 adobeRGB1998 | 282×424 | 0.0151 | 0.3714 | — | pass |
| masked-crop | TIFF16 adobeRGB1998 | 282×424 | 0.0200 | 0.0538 | — | pass |
| level-edge | preview | 432×288 | 0.0093 | 0.3391 | 0.0439 | pass |
| level-edge | preview thumb | 240×160 | 0.0132 | 0.3843 | — | pass |
| level-edge | detail | 251×148 | 0.0145 | 0.3738 | — | pass |
| level-edge | thumb | 240×160 | 0.0091 | 0.3397 | — | pass |
| level-edge | JPEG sRGB | 432×288 | 0.0080 | 0.3084 | — | pass |
| level-edge | TIFF8 sRGB | 432×288 | 0.0080 | 0.3084 | — | pass |
| level-edge | TIFF16 sRGB | 432×288 | 0.0066 | 0.0473 | — | pass |
| level-edge | JPEG displayP3 | 432×288 | 0.0093 | 0.3391 | — | pass |
| level-edge | TIFF8 displayP3 | 432×288 | 0.0093 | 0.3391 | — | pass |
| level-edge | TIFF16 displayP3 | 432×288 | 0.0071 | 0.0482 | — | pass |
| level-edge | JPEG adobeRGB1998 | 432×288 | 0.0120 | 0.3735 | — | pass |
| level-edge | TIFF8 adobeRGB1998 | 432×288 | 0.0120 | 0.3735 | — | pass |
| level-edge | TIFF16 adobeRGB1998 | 432×288 | 0.0127 | 0.0519 | — | pass |
| level-cut | preview | 402×225 | 0.0260 | 0.6176 | 0.0537 | pass |
| level-cut | preview thumb | 240×135 | 0.0385 | 0.6400 | — | pass |
| level-cut | detail | 234×115 | 0.0194 | 0.4112 | — | pass |
| level-cut | thumb | 240×135 | 0.0261 | 0.6156 | — | pass |
| level-cut | JPEG sRGB | 402×225 | 0.0225 | 0.5371 | — | pass |
| level-cut | TIFF8 sRGB | 402×225 | 0.0225 | 0.5371 | — | pass |
| level-cut | TIFF16 sRGB | 402×225 | 0.0145 | 0.0703 | — | pass |
| level-cut | JPEG displayP3 | 402×225 | 0.0260 | 0.6176 | — | pass |
| level-cut | TIFF8 displayP3 | 402×225 | 0.0260 | 0.6176 | — | pass |
| level-cut | TIFF16 displayP3 | 402×225 | 0.0158 | 0.0724 | — | pass |
| level-cut | JPEG adobeRGB1998 | 402×225 | 0.0326 | 0.6477 | — | pass |
| level-cut | TIFF8 adobeRGB1998 | 402×225 | 0.0326 | 0.6477 | — | pass |
| level-cut | TIFF16 adobeRGB1998 | 402×225 | 0.0182 | 0.0734 | — | pass |
| level-whole | preview | 506×360 | 0.0123 | 0.4279 | 0.0244 | pass |
| level-whole | preview thumb | 240×171 | 0.0199 | 0.5616 | — | pass |
| level-whole | detail | 294×185 | 0.0183 | 0.4488 | — | pass |
| level-whole | thumb | 240×171 | 0.0122 | 0.4283 | — | pass |
| level-whole | JPEG sRGB | 506×360 | 0.0110 | 0.4040 | — | pass |
| level-whole | TIFF8 sRGB | 506×360 | 0.0110 | 0.4040 | — | pass |
| level-whole | TIFF16 sRGB | 506×360 | 0.0078 | 0.0694 | — | pass |
| level-whole | JPEG displayP3 | 506×360 | 0.0123 | 0.4279 | — | pass |
| level-whole | TIFF8 displayP3 | 506×360 | 0.0123 | 0.4279 | — | pass |
| level-whole | TIFF16 displayP3 | 506×360 | 0.0082 | 0.0743 | — | pass |
| level-whole | JPEG adobeRGB1998 | 506×360 | 0.0163 | 0.5312 | — | pass |
| level-whole | TIFF8 adobeRGB1998 | 506×360 | 0.0163 | 0.5312 | — | pass |
| level-whole | TIFF16 adobeRGB1998 | 506×360 | 0.0096 | 0.0782 | — | pass |
| level-whole-keystone | preview | 537×336 | 0.0128 | 0.4663 | 0.0415 | pass |
| level-whole-keystone | preview thumb | 240×151 | 0.0191 | 0.5742 | — | pass |
| level-whole-keystone | detail | 312×172 | 0.0209 | 0.5846 | — | pass |
| level-whole-keystone | thumb | 240×151 | 0.0130 | 0.4765 | — | pass |
| level-whole-keystone | JPEG sRGB | 537×336 | 0.0115 | 0.4391 | — | pass |
| level-whole-keystone | TIFF8 sRGB | 537×336 | 0.0115 | 0.4391 | — | pass |
| level-whole-keystone | TIFF16 sRGB | 537×336 | 0.0084 | 0.0762 | — | pass |
| level-whole-keystone | JPEG displayP3 | 537×336 | 0.0128 | 0.4663 | — | pass |
| level-whole-keystone | TIFF8 displayP3 | 537×336 | 0.0128 | 0.4663 | — | pass |
| level-whole-keystone | TIFF16 displayP3 | 537×336 | 0.0088 | 0.0808 | — | pass |
| level-whole-keystone | JPEG adobeRGB1998 | 537×336 | 0.0163 | 0.5447 | — | pass |
| level-whole-keystone | TIFF8 adobeRGB1998 | 537×336 | 0.0163 | 0.5447 | — | pass |
| level-whole-keystone | TIFF16 adobeRGB1998 | 537×336 | 0.0101 | 0.0842 | — | pass |
| level-whole-cut | preview | 352×501 | 0.0128 | 0.4464 | 0.0146 | pass |
| level-whole-cut | preview thumb | 169×240 | 0.0210 | 0.5752 | — | pass |
| level-whole-cut | detail | 205×256 | 0.0171 | 0.4391 | — | pass |
| level-whole-cut | thumb | 169×240 | 0.0131 | 0.4494 | — | pass |
| level-whole-cut | JPEG sRGB | 352×501 | 0.0111 | 0.4104 | — | pass |
| level-whole-cut | TIFF8 sRGB | 352×501 | 0.0111 | 0.4104 | — | pass |
| level-whole-cut | TIFF16 sRGB | 352×501 | 0.0080 | 0.0675 | — | pass |
| level-whole-cut | JPEG displayP3 | 352×501 | 0.0128 | 0.4464 | — | pass |
| level-whole-cut | TIFF8 displayP3 | 352×501 | 0.0128 | 0.4464 | — | pass |
| level-whole-cut | TIFF16 displayP3 | 352×501 | 0.0084 | 0.0714 | — | pass |
| level-whole-cut | JPEG adobeRGB1998 | 352×501 | 0.0162 | 0.5280 | — | pass |
| level-whole-cut | TIFF8 adobeRGB1998 | 352×501 | 0.0162 | 0.5280 | — | pass |
| level-whole-cut | TIFF16 adobeRGB1998 | 352×501 | 0.0099 | 0.0756 | — | pass |
| level-negative-scanFirst | preview | 263×205 | 0.0395 | 0.6926 | 0.1978 | pass |
| level-negative-scanFirst | preview thumb | 240×188 | 0.0584 | 0.7925 | — | pass |
| level-negative-scanFirst | detail | 154×105 | 0.0330 | 0.5098 | — | pass |
| level-negative-scanFirst | thumb | 240×188 | 0.0404 | 0.6989 | — | pass |
| level-negative-scanFirst | JPEG sRGB | 263×205 | 0.0312 | 0.5609 | — | pass |
| level-negative-scanFirst | TIFF8 sRGB | 263×205 | 0.0312 | 0.5609 | — | pass |
| level-negative-scanFirst | TIFF16 sRGB | 263×205 | 0.0199 | 0.0791 | — | pass |
| level-negative-scanFirst | JPEG displayP3 | 263×205 | 0.0395 | 0.6926 | — | pass |
| level-negative-scanFirst | TIFF8 displayP3 | 263×205 | 0.0395 | 0.6926 | — | pass |
| level-negative-scanFirst | TIFF16 displayP3 | 263×205 | 0.0233 | 0.0796 | — | pass |
| level-negative-scanFirst | JPEG adobeRGB1998 | 263×205 | 0.0582 | 0.8276 | — | pass |
| level-negative-scanFirst | TIFF8 adobeRGB1998 | 263×205 | 0.0582 | 0.8276 | — | pass |
| level-negative-scanFirst | TIFF16 adobeRGB1998 | 263×205 | 0.0276 | 0.0813 | — | pass |
| level-negative-wholeScan | preview | 299×245 | 0.0381 | 0.6832 | 0.2026 | pass |
| level-negative-wholeScan | preview thumb | 240×197 | 0.0546 | 0.7852 | — | pass |
| level-negative-wholeScan | detail | 175×126 | 0.0385 | 0.6835 | — | pass |
| level-negative-wholeScan | thumb | 240×197 | 0.0386 | 0.6916 | — | pass |
| level-negative-wholeScan | JPEG sRGB | 299×245 | 0.0309 | 0.5562 | — | pass |
| level-negative-wholeScan | TIFF8 sRGB | 299×245 | 0.0309 | 0.5562 | — | pass |
| level-negative-wholeScan | TIFF16 sRGB | 299×245 | 0.0213 | 0.0762 | — | pass |
| level-negative-wholeScan | JPEG displayP3 | 299×245 | 0.0381 | 0.6832 | — | pass |
| level-negative-wholeScan | TIFF8 displayP3 | 299×245 | 0.0381 | 0.6832 | — | pass |
| level-negative-wholeScan | TIFF16 displayP3 | 299×245 | 0.0242 | 0.0764 | — | pass |
| level-negative-wholeScan | JPEG adobeRGB1998 | 299×245 | 0.0561 | 0.8276 | — | pass |
| level-negative-wholeScan | TIFF8 adobeRGB1998 | 299×245 | 0.0561 | 0.8276 | — | pass |
| level-negative-wholeScan | TIFF16 adobeRGB1998 | 299×245 | 0.0275 | 0.0789 | — | pass |
| level-keystone | preview | 377×251 | 0.0216 | 0.5984 | 0.0513 | pass |
| level-keystone | preview thumb | 240×160 | 0.0363 | 0.6475 | — | pass |
| level-keystone | detail | 219×129 | 0.0135 | 0.3700 | — | pass |
| level-keystone | thumb | 240×160 | 0.0229 | 0.6187 | — | pass |
| level-keystone | JPEG sRGB | 377×251 | 0.0201 | 0.5305 | — | pass |
| level-keystone | TIFF8 sRGB | 377×251 | 0.0201 | 0.5305 | — | pass |
| level-keystone | TIFF16 sRGB | 377×251 | 0.0127 | 0.0713 | — | pass |
| level-keystone | JPEG displayP3 | 377×251 | 0.0216 | 0.5984 | — | pass |
| level-keystone | TIFF8 displayP3 | 377×251 | 0.0216 | 0.5984 | — | pass |
| level-keystone | TIFF16 displayP3 | 377×251 | 0.0136 | 0.0786 | — | pass |
| level-keystone | JPEG adobeRGB1998 | 377×251 | 0.0282 | 0.6187 | — | pass |
| level-keystone | TIFF8 adobeRGB1998 | 377×251 | 0.0282 | 0.6187 | — | pass |
| level-keystone | TIFF16 adobeRGB1998 | 377×251 | 0.0167 | 0.0823 | — | pass |
| level-turned | preview | 199×404 | 0.0162 | 0.4300 | 0.0684 | pass |
| level-turned | preview thumb | 119×240 | 0.0294 | 0.5130 | — | pass |
| level-turned | detail | 117×207 | 0.0121 | 0.3461 | — | pass |
| level-turned | thumb | 119×240 | 0.0167 | 0.4296 | — | pass |
| level-turned | JPEG sRGB | 199×404 | 0.0149 | 0.3984 | — | pass |
| level-turned | TIFF8 sRGB | 199×404 | 0.0149 | 0.3984 | — | pass |
| level-turned | TIFF16 sRGB | 199×404 | 0.0121 | 0.0706 | — | pass |
| level-turned | JPEG displayP3 | 199×404 | 0.0162 | 0.4300 | — | pass |
| level-turned | TIFF8 displayP3 | 199×404 | 0.0162 | 0.4300 | — | pass |
| level-turned | TIFF16 displayP3 | 199×404 | 0.0130 | 0.0801 | — | pass |
| level-turned | JPEG adobeRGB1998 | 199×404 | 0.0212 | 0.4673 | — | pass |
| level-turned | TIFF8 adobeRGB1998 | 199×404 | 0.0212 | 0.4673 | — | pass |
| level-turned | TIFF16 adobeRGB1998 | 199×404 | 0.0158 | 0.0875 | — | pass |
| level-legacy | preview | 442×294 | 0.0118 | 0.4049 | 0.0195 | pass |
| level-legacy | preview thumb | 240×160 | 0.0201 | 0.4609 | — | pass |
| level-legacy | detail | 257×151 | 0.0199 | 0.4639 | — | pass |
| level-legacy | thumb | 240×160 | 0.0121 | 0.4076 | — | pass |
| level-legacy | JPEG sRGB | 442×294 | 0.0111 | 0.3659 | — | pass |
| level-legacy | TIFF8 sRGB | 442×294 | 0.0111 | 0.3659 | — | pass |
| level-legacy | TIFF16 sRGB | 442×294 | 0.0079 | 0.0604 | — | pass |
| level-legacy | JPEG displayP3 | 442×294 | 0.0118 | 0.4049 | — | pass |
| level-legacy | TIFF8 displayP3 | 442×294 | 0.0118 | 0.4049 | — | pass |
| level-legacy | TIFF16 displayP3 | 442×294 | 0.0081 | 0.0615 | — | pass |
| level-legacy | JPEG adobeRGB1998 | 442×294 | 0.0141 | 0.4135 | — | pass |
| level-legacy | TIFF8 adobeRGB1998 | 442×294 | 0.0141 | 0.4135 | — | pass |
| level-legacy | TIFF16 adobeRGB1998 | 442×294 | 0.0092 | 0.0635 | — | pass |
| level-masked-crop | preview | 286×431 | 0.0192 | 0.5660 | 0.6274 | pass |
| level-masked-crop | preview thumb | 160×240 | 0.0290 | 0.6362 | — | pass |
| level-masked-crop | detail | 167×221 | 0.0221 | 0.4370 | — | pass |
| level-masked-crop | thumb | 160×240 | 0.0178 | 0.5571 | — | pass |
| level-masked-crop | JPEG sRGB | 286×431 | 0.0163 | 0.5035 | — | pass |
| level-masked-crop | TIFF8 sRGB | 286×431 | 0.0163 | 0.5035 | — | pass |
| level-masked-crop | TIFF16 sRGB | 286×431 | 0.0120 | 0.0815 | — | pass |
| level-masked-crop | JPEG displayP3 | 286×431 | 0.0192 | 0.5660 | — | pass |
| level-masked-crop | TIFF8 displayP3 | 286×431 | 0.0192 | 0.5660 | — | pass |
| level-masked-crop | TIFF16 displayP3 | 286×431 | 0.0128 | 0.0825 | — | pass |
| level-masked-crop | JPEG adobeRGB1998 | 286×431 | 0.0205 | 0.5892 | — | pass |
| level-masked-crop | TIFF8 adobeRGB1998 | 286×431 | 0.0205 | 0.5892 | — | pass |
| level-masked-crop | TIFF16 adobeRGB1998 | 286×431 | 0.0176 | 0.0822 | — | pass |
| level-crop | preview | 275×100 | 0.0132 | 0.3501 | 0.4224 | pass |
| level-crop | preview thumb | 240×88 | 0.0241 | 0.3967 | — | pass |
| level-crop | detail | 161×51 | 0.0103 | 0.3688 | — | pass |
| level-crop | thumb | 240×88 | 0.0125 | 0.3315 | — | pass |
| level-crop | JPEG sRGB | 275×100 | 0.0106 | 0.3094 | — | pass |
| level-crop | TIFF8 sRGB | 275×100 | 0.0106 | 0.3094 | — | pass |
| level-crop | TIFF16 sRGB | 275×100 | 0.0090 | 0.0413 | — | pass |
| level-crop | JPEG displayP3 | 275×100 | 0.0132 | 0.3501 | — | pass |
| level-crop | TIFF8 displayP3 | 275×100 | 0.0132 | 0.3501 | — | pass |
| level-crop | TIFF16 displayP3 | 275×100 | 0.0100 | 0.0430 | — | pass |
| level-crop | JPEG adobeRGB1998 | 275×100 | 0.0142 | 0.3553 | — | pass |
| level-crop | TIFF8 adobeRGB1998 | 275×100 | 0.0142 | 0.3553 | — | pass |
| level-crop | TIFF16 adobeRGB1998 | 275×100 | 0.0107 | 0.0434 | — | pass |
| level-local | preview | 444×296 | 0.0071 | 0.2844 | 0.0366 | pass |
| level-local | preview thumb | 240×160 | 0.0146 | 0.3823 | — | pass |
| level-local | detail | 258×152 | 0.0117 | 0.3411 | — | pass |
| level-local | thumb | 240×160 | 0.0075 | 0.2820 | — | pass |
| level-local | JPEG sRGB | 444×296 | 0.0064 | 0.2698 | — | pass |
| level-local | TIFF8 sRGB | 444×296 | 0.0064 | 0.2698 | — | pass |
| level-local | TIFF16 sRGB | 444×296 | 0.0053 | 0.0437 | — | pass |
| level-local | JPEG displayP3 | 444×296 | 0.0071 | 0.2844 | — | pass |
| level-local | TIFF8 displayP3 | 444×296 | 0.0071 | 0.2844 | — | pass |
| level-local | TIFF16 displayP3 | 444×296 | 0.0060 | 0.0448 | — | pass |
| level-local | JPEG adobeRGB1998 | 444×296 | 0.0096 | 0.3300 | — | pass |
| level-local | TIFF8 adobeRGB1998 | 444×296 | 0.0096 | 0.3300 | — | pass |
| level-local | TIFF16 adobeRGB1998 | 444×296 | 0.0120 | 0.0492 | — | pass |
| level-component-linear | preview | 274×416 | 0.0177 | 0.5266 | 0.0244 | pass |
| level-component-linear | preview thumb | 159×240 | 0.0282 | 0.5827 | — | pass |
| level-component-linear | detail | 160×213 | 0.0144 | 0.4017 | — | pass |
| level-component-linear | thumb | 159×240 | 0.0170 | 0.5160 | — | pass |
| level-component-linear | JPEG sRGB | 274×416 | 0.0157 | 0.4623 | — | pass |
| level-component-linear | TIFF8 sRGB | 274×416 | 0.0157 | 0.4623 | — | pass |
| level-component-linear | TIFF16 sRGB | 274×416 | 0.0109 | 0.0736 | — | pass |
| level-component-linear | JPEG displayP3 | 274×416 | 0.0177 | 0.5266 | — | pass |
| level-component-linear | TIFF8 displayP3 | 274×416 | 0.0177 | 0.5266 | — | pass |
| level-component-linear | TIFF16 displayP3 | 274×416 | 0.0114 | 0.0809 | — | pass |
| level-component-linear | JPEG adobeRGB1998 | 274×416 | 0.0217 | 0.5497 | — | pass |
| level-component-linear | TIFF8 adobeRGB1998 | 274×416 | 0.0217 | 0.5497 | — | pass |
| level-component-linear | TIFF16 adobeRGB1998 | 274×416 | 0.0147 | 0.0861 | — | pass |
| level-component-luminance | preview | 274×416 | 0.0199 | 0.5648 | 0.0366 | pass |
| level-component-luminance | preview thumb | 159×240 | 0.0347 | 0.6172 | — | pass |
| level-component-luminance | detail | 160×213 | 0.0176 | 0.4269 | — | pass |
| level-component-luminance | thumb | 159×240 | 0.0203 | 0.5758 | — | pass |
| level-component-luminance | JPEG sRGB | 274×416 | 0.0180 | 0.4909 | — | pass |
| level-component-luminance | TIFF8 sRGB | 274×416 | 0.0180 | 0.4909 | — | pass |
| level-component-luminance | TIFF16 sRGB | 274×416 | 0.0122 | 0.0774 | — | pass |
| level-component-luminance | JPEG displayP3 | 274×416 | 0.0199 | 0.5648 | — | pass |
| level-component-luminance | TIFF8 displayP3 | 274×416 | 0.0199 | 0.5648 | — | pass |
| level-component-luminance | TIFF16 displayP3 | 274×416 | 0.0129 | 0.0844 | — | pass |
| level-component-luminance | JPEG adobeRGB1998 | 274×416 | 0.0241 | 0.5626 | — | pass |
| level-component-luminance | TIFF8 adobeRGB1998 | 274×416 | 0.0241 | 0.5626 | — | pass |
| level-component-luminance | TIFF16 adobeRGB1998 | 274×416 | 0.0164 | 0.0894 | — | pass |
| level-component-color | preview | 274×416 | 0.0191 | 0.5737 | 0.0269 | pass |
| level-component-color | preview thumb | 159×240 | 0.0305 | 0.5912 | — | pass |
| level-component-color | detail | 160×213 | 0.0152 | 0.4032 | — | pass |
| level-component-color | thumb | 159×240 | 0.0180 | 0.5603 | — | pass |
| level-component-color | JPEG sRGB | 274×416 | 0.0164 | 0.4849 | — | pass |
| level-component-color | TIFF8 sRGB | 274×416 | 0.0164 | 0.4849 | — | pass |
| level-component-color | TIFF16 sRGB | 274×416 | 0.0109 | 0.0762 | — | pass |
| level-component-color | JPEG displayP3 | 274×416 | 0.0191 | 0.5737 | — | pass |
| level-component-color | TIFF8 displayP3 | 274×416 | 0.0191 | 0.5737 | — | pass |
| level-component-color | TIFF16 displayP3 | 274×416 | 0.0114 | 0.0799 | — | pass |
| level-component-color | JPEG adobeRGB1998 | 274×416 | 0.0226 | 0.5628 | — | pass |
| level-component-color | TIFF8 adobeRGB1998 | 274×416 | 0.0226 | 0.5628 | — | pass |
| level-component-color | TIFF16 adobeRGB1998 | 274×416 | 0.0148 | 0.0849 | — | pass |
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
| level-measured-refresh | preview | 440×294 | 0.0094 | 0.3470 | 0.0293 | pass |
| level-measured-refresh | preview thumb | 240×161 | 0.0228 | 0.5115 | — | pass |
| level-measured-refresh | detail | 256×151 | 0.0151 | 0.3884 | — | pass |
| level-measured-refresh | thumb | 240×161 | 0.0115 | 0.3772 | — | pass |
| level-measured-refresh | JPEG sRGB | 440×294 | 0.0080 | 0.3076 | — | pass |
| level-measured-refresh | TIFF8 sRGB | 440×294 | 0.0080 | 0.3076 | — | pass |
| level-measured-refresh | TIFF16 sRGB | 440×294 | 0.0064 | 0.0474 | — | pass |
| level-measured-refresh | JPEG displayP3 | 440×294 | 0.0094 | 0.3470 | — | pass |
| level-measured-refresh | TIFF8 displayP3 | 440×294 | 0.0094 | 0.3470 | — | pass |
| level-measured-refresh | TIFF16 displayP3 | 440×294 | 0.0069 | 0.0482 | — | pass |
| level-measured-refresh | JPEG adobeRGB1998 | 440×294 | 0.0118 | 0.3725 | — | pass |
| level-measured-refresh | TIFF8 adobeRGB1998 | 440×294 | 0.0118 | 0.3725 | — | pass |
| level-measured-refresh | TIFF16 adobeRGB1998 | 440×294 | 0.0125 | 0.0509 | — | pass |
| level-manual-refresh | preview | 440×294 | 0.0104 | 0.3680 | 0.0293 | pass |
| level-manual-refresh | preview thumb | 240×161 | 0.0244 | 0.5115 | — | pass |
| level-manual-refresh | detail | 256×151 | 0.0156 | 0.3918 | — | pass |
| level-manual-refresh | thumb | 240×161 | 0.0125 | 0.4100 | — | pass |
| level-manual-refresh | JPEG sRGB | 440×294 | 0.0092 | 0.3355 | — | pass |
| level-manual-refresh | TIFF8 sRGB | 440×294 | 0.0092 | 0.3355 | — | pass |
| level-manual-refresh | TIFF16 sRGB | 440×294 | 0.0072 | 0.0572 | — | pass |
| level-manual-refresh | JPEG displayP3 | 440×294 | 0.0104 | 0.3680 | — | pass |
| level-manual-refresh | TIFF8 displayP3 | 440×294 | 0.0104 | 0.3680 | — | pass |
| level-manual-refresh | TIFF16 displayP3 | 440×294 | 0.0077 | 0.0598 | — | pass |
| level-manual-refresh | JPEG adobeRGB1998 | 440×294 | 0.0134 | 0.4058 | — | pass |
| level-manual-refresh | TIFF8 adobeRGB1998 | 440×294 | 0.0134 | 0.4058 | — | pass |
| level-manual-refresh | TIFF16 adobeRGB1998 | 440×294 | 0.0136 | 0.0660 | — | pass |
| manual-aperture-refresh | preview | 480×320 | 0.0083 | 0.3329 | 0.1489 | pass |
| manual-aperture-refresh | preview thumb | 240×160 | 0.0794 | 0.9022 | — | pass |
| manual-aperture-refresh | detail | 279×164 | 0.0163 | 0.3984 | — | pass |
| manual-aperture-refresh | thumb | 240×160 | 0.0080 | 0.3395 | — | pass |
| manual-aperture-refresh | JPEG sRGB | 480×320 | 0.0073 | 0.3204 | — | pass |
| manual-aperture-refresh | TIFF8 sRGB | 480×320 | 0.0073 | 0.3204 | — | pass |
| manual-aperture-refresh | TIFF16 sRGB | 480×320 | 0.0058 | 0.0509 | — | pass |
| manual-aperture-refresh | JPEG displayP3 | 480×320 | 0.0083 | 0.3329 | — | pass |
| manual-aperture-refresh | TIFF8 displayP3 | 480×320 | 0.0083 | 0.3329 | — | pass |
| manual-aperture-refresh | TIFF16 displayP3 | 480×320 | 0.0064 | 0.0529 | — | pass |
| manual-aperture-refresh | JPEG adobeRGB1998 | 480×320 | 0.0111 | 0.3744 | — | pass |
| manual-aperture-refresh | TIFF8 adobeRGB1998 | 480×320 | 0.0111 | 0.3744 | — | pass |
| manual-aperture-refresh | TIFF16 adobeRGB1998 | 480×320 | 0.0128 | 0.0570 | — | pass |
| virtual-roll | preview | 327×212 | 0.0068 | 0.2908 | 0.0854 | pass |
| virtual-roll | preview thumb | 240×156 | 0.0116 | 0.3681 | — | pass |
| virtual-roll | detail | 191×109 | 0.0104 | 0.3317 | — | pass |
| virtual-roll | thumb | 240×156 | 0.0209 | 0.4255 | — | pass |
| virtual-roll | JPEG sRGB | 327×212 | 0.0058 | 0.2739 | — | pass |
| virtual-roll | TIFF8 sRGB | 327×212 | 0.0058 | 0.2739 | — | pass |
| virtual-roll | TIFF16 sRGB | 327×212 | 0.0050 | 0.0376 | — | pass |
| virtual-roll | JPEG displayP3 | 327×212 | 0.0068 | 0.2908 | — | pass |
| virtual-roll | TIFF8 displayP3 | 327×212 | 0.0068 | 0.2908 | — | pass |
| virtual-roll | TIFF16 displayP3 | 327×212 | 0.0054 | 0.0387 | — | pass |
| virtual-roll | JPEG adobeRGB1998 | 327×212 | 0.0089 | 0.3536 | — | pass |
| virtual-roll | TIFF8 adobeRGB1998 | 327×212 | 0.0089 | 0.3536 | — | pass |
| virtual-roll | TIFF16 adobeRGB1998 | 327×212 | 0.0121 | 0.0438 | — | pass |
| 24MP | preview | 1600×1067 | 0.0261 | 0.4931 | 0.6274 | pass |
| 24MP | preview thumb | 240×161 | 0.0332 | 0.5192 | — | pass |
| 24MP | detail | 2560×1440 | 0.0365 | 0.6174 | — | pass |
| 24MP | fractional detail | 2561×1440 | 0.0431 | 0.6856 | — | pass |
| 24MP | thumb | 240×160 | 0.0141 | 0.4101 | — | pass |
