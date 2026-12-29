// Core Image colour kernels for the macOS image pipeline.
//
// Each [[stitchable]] function is a line-for-line port of the Core Image
// Kernel Language source that shipped up to 0.17.0, so a negative renders the
// same pixels as before. Keep every clamp, floor and branch in step with the
// portable CPU reference in JNLCore (DensityDevelopmentProfile and
// NegativeDeveloper) and the GPU/CPU parity diagnostics.
//
// This file is compiled ahead of time by scripts/build-metal-kernels.sh into
// JNLKernels.metallib, which SwiftPM embeds into the app binary. After editing
// it, run that script and commit the regenerated metallib and checksum file,
// then compare renders with scripts/gpu-render-parity.sh.
//
// Core Image compiled CIKL with Metal's default fast maths, and so is this
// file. On 1M random samples per kernel the output is bit-identical to the
// CIKL kernels, except the skin ellipse below (within 2.4e-7). Do not switch
// to -fno-fast-math: that moves every kernel by a few ULP, enough to flip the
// skin classifier's hard thresholds on isolated pixels.

#include <metal_stdlib>
#include <CoreImage/CoreImage.h>

using namespace metal;

namespace jnl {

// GLSL/CIKL mod(): x - y * floor(x / y). Metal's fmod() truncates instead and
// keeps the sign of x, which would move negative hues by a full turn.
inline float glslMod(float x, float y) {
    return x - y * floor(x / y);
}

inline bool outsideAperture(float2 uv, float4 aperture) {
    return uv.x < aperture.x || uv.x > aperture.x + aperture.z ||
           uv.y < aperture.y || uv.y > aperture.y + aperture.w;
}

/// The bare light through a perforation is brighter than clear film, even
/// when the sensor clips the three channels at different ceilings.  Keep this
/// in step with `FilmHole.isIlluminated` in JNLCore.
inline bool illuminatedHole(float3 sample, float3 clearFilm) {
    float sampleLuma = dot(sample, float3(0.2126, 0.7152, 0.0722));
    float clearLuma = dot(clearFilm, float3(0.2126, 0.7152, 0.0722));
    float3 encoded = mix(sample * 12.92,
        1.055 * pow(sample, float3(1.0 / 2.4)) - 0.055,
        step(float3(0.0031308), sample));
    float encodedLuma = dot(encoded, float3(0.2126, 0.7152, 0.0722));
    if (encodedLuma <= 0.90) return false;
    int judgedChannels = int(clearFilm.r < 0.75) + int(clearFilm.g < 0.75) + int(clearFilm.b < 0.75);
    int brighterChannels = int(clearFilm.r >= 0.75 || sample.r >= clearFilm.r * 1.12)
        + int(clearFilm.g >= 0.75 || sample.g >= clearFilm.g * 1.12)
        + int(clearFilm.b >= 0.75 || sample.b >= clearFilm.b * 1.12);
    if (min(sample.r, min(sample.g, sample.b)) < 0.60) return false;
    if (judgedChannels == 0) return sampleLuma >= clearLuma * 1.05;
    if (brighterChannels < judgedChannels) return false;
    return sampleLuma >= clearLuma * 1.12;
}

/// sRGB transfer function applied to non-negative linear light.
inline float3 encodeSRGB(float3 linear) {
    return mix(
        linear * 12.92,
        1.055 * pow(linear, float3(1.0 / 2.4)) - 0.055,
        step(float3(0.0031308), linear)
    );
}

/// Inverse sRGB transfer function applied to values already in [0, 1].
inline float3 decodeSRGB(float3 perceptual) {
    return mix(
        perceptual / 12.92,
        pow((perceptual + 0.055) / 1.055, float3(2.4)),
        step(float3(0.04045), perceptual)
    );
}

inline float smooth(float value) {
    float t = clamp(value, 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

inline float descending(float value, float fullUntil, float zeroAt) {
    return 1.0 - smooth((value - fullUntil) / max(0.000001, zeroAt - fullUntil));
}

inline float band(float value, float lowerZero, float lowerFull, float upperFull, float upperZero) {
    float rising = smooth((value - lowerZero) / max(0.000001, lowerFull - lowerZero));
    float falling = 1.0 - smooth((value - upperFull) / max(0.000001, upperZero - upperFull));
    return clamp(min(rising, falling), 0.0, 1.0);
}

/// Skin-tone likelihood of an sRGB-encoded colour, shared by the local tone
/// and skin protection kernels.
inline float skin(float3 color) {
    float maximum = max(color.r, max(color.g, color.b));
    float minimum = min(color.r, min(color.g, color.b));
    float chroma = maximum - minimum;
    if (maximum <= 0.06 || maximum >= 0.985 || chroma <= 0.015) return 0.0;

    float hue = 0.0;
    if (maximum == color.r) hue = 60.0 * glslMod((color.g - color.b) / chroma, 6.0);
    else if (maximum == color.g) hue = 60.0 * ((color.b - color.r) / chroma + 2.0);
    else hue = 60.0 * ((color.r - color.g) / chroma + 4.0);
    if (hue < 0.0) hue += 360.0;
    float hueDistance = min(abs(hue - 24.0), 360.0 - abs(hue - 24.0));
    float hueScore = descending(hueDistance, 12.0, 48.0);

    float saturation = chroma / max(maximum, 0.000001);
    float saturationScore = band(saturation, 0.025, 0.09, 0.68, 0.92);
    float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    float lumaScore = band(luma, 0.035, 0.10, 0.88, 0.98);
    float cb = 0.5 - 0.168736 * color.r - 0.331264 * color.g + 0.5 * color.b;
    float cr = 0.5 + 0.5 * color.r - 0.418688 * color.g - 0.081312 * color.b;
    // CIKL wrote pow(x, 2.0). Fast-math pow() stays a call into the GPU
    // compiler and is undefined for the negative bases that occur here, so
    // spell the squares out (within a few ULP of the old GPU result).
    float cbDistance = (cb - 0.42) / 0.16;
    float crDistance = (cr - 0.595) / 0.13;
    float ellipse = sqrt(cbDistance * cbDistance + crDistance * crDistance);
    return clamp(hueScore * saturationScore * lumaScore * descending(ellipse, 0.42, 1.18), 0.0, 1.0);
}

} // namespace jnl

/// Negative development: the density (densityV1) path with optional crosstalk
/// unmixing or ColorChecker calibration, or the legacy perceptual inversion
/// with its early sprocket matte.
[[stitchable]] float4 jnlNegative(
    coreimage::sample_t pixel,
    float4 low,
    float4 high,
    float4 curveGamma,
    float saturation,
    float4 bounds,
    float4 aperture,
    float preserveSprockets,
    float4 borderColor,
    float4 paperColor,
    float4 clearFilm,
    float useDensity,
    float4 densityBase,
    float4 densityRange,
    float4 densityRow0,
    float4 densityRow1,
    float4 densityRow2,
    float densityCrosstalkStrength,
    float densityGrade,
    float densityPaperResponse,
    float4 densityChannelSlope,
    float flatMaster,
    coreimage::destination dest
) {
    float3 linear = max(pixel.rgb, float3(0.0));
    float3 perceptual = jnl::encodeSRGB(linear);

    float3 positive = float3(0.0);
    float3 densityPositiveLinear = float3(0.0);
    if (useDensity > 0.5) {
        float3 rawDensity = log(
            max(densityBase.rgb, float3(0.000001)) /
            max(linear, float3(0.000001))
        ) / log(10.0);
        float3 normalizedDensity;
        if (densityChannelSlope.a > 0.5) {
            // ColorChecker calibration: unmix (Dmax - density) and fix each
            // channel's contrast by its slope, anchored at Dmax. Mirrors
            // DensityDevelopmentProfile.calibratedNormalizedDensity.
            float3 plain = rawDensity / max(densityRange.rgb, float3(0.025));
            float3 gap = densityRange.rgb - rawDensity;
            float3 unmixedGap = float3(
                dot(densityRow0.rgb, gap),
                dot(densityRow1.rgb, gap),
                dot(densityRow2.rgb, gap)
            );
            float scale = max(dot(densityRow1.rgb, densityRange.rgb), 0.000001);
            float3 calibrated = float3(1.0) - unmixedGap / (scale * max(densityChannelSlope.rgb, float3(0.05)));
            normalizedDensity = mix(plain, calibrated, clamp(densityCrosstalkStrength, 0.0, 1.0));
        } else {
            float3 unmixedDensity = float3(
                dot(densityRow0.rgb, rawDensity),
                dot(densityRow1.rgb, rawDensity),
                dot(densityRow2.rgb, rawDensity)
            );
            rawDensity = mix(rawDensity, unmixedDensity, clamp(densityCrosstalkStrength, 0.0, 1.0));
            normalizedDensity = rawDensity / max(densityRange.rgb, float3(0.025));
        }
        // Preserve both tails through geometry and resampling. Only the
        // final integer TIFF raster clips values outside the file range.
        if (flatMaster > 0.5) return float4(0.10 + 0.75 * normalizedDensity, pixel.a);
        normalizedDensity = clamp(normalizedDensity, 0.0, 1.0);
        float grade = clamp(densityGrade, 0.001, 8.0);
        float denominator = max(pow(10.0, grade) - 1.0, 0.000001);
        densityPositiveLinear = clamp(
            (pow(float3(10.0), normalizedDensity * grade) - 1.0) / denominator,
            0.0,
            1.0
        );
        // Keep neutral exactly identical to the historic density path. The
        // soft and contrasty responses model the modest grade changes of
        // colour print paper and retain exact black and white endpoints.
        float paperMultiplier = densityPaperResponse > 1.5 ? 1.22 :
            (densityPaperResponse > 0.5 ? 0.78 : 1.0);
        if (paperMultiplier != 1.0) {
            float paperGrade = clamp(grade * paperMultiplier, 0.001, 8.0);
            float paperDenominator = max(pow(10.0, paperGrade) - 1.0, 0.000001);
            densityPositiveLinear = clamp(
                (pow(float3(10.0), normalizedDensity * paperGrade) - 1.0) / paperDenominator,
                0.0,
                1.0
            );
        }
    } else {
        float3 span = max(high.rgb - low.rgb, float3(0.001));
        positive = clamp((high.rgb - perceptual) / span, 0.0, 1.0);
        positive = pow(positive, curveGamma.rgb);
        positive = positive * positive * (3.0 - 2.0 * positive);
    }

    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (preserveSprockets > 0.5 && jnl::outsideAperture(uv, aperture)) {
        float3 matte = borderColor.rgb;
        if (jnl::illuminatedHole(linear, clearFilm.rgb)) matte = paperColor.rgb;
        return float4(matte, pixel.a);
    }

    if (useDensity > 0.5) {
        float linearLuma = dot(densityPositiveLinear, float3(0.2126, 0.7152, 0.0722));
        densityPositiveLinear = clamp(
            float3(linearLuma) + saturation * (densityPositiveLinear - float3(linearLuma)),
            0.0,
            1.0
        );
        return float4(densityPositiveLinear, pixel.a);
    }

    float luma = dot(positive, float3(0.2126, 0.7152, 0.0722));
    positive = clamp(float3(luma) + saturation * (positive - float3(luma)), 0.0, 1.0);
    return float4(jnl::decodeSRGB(positive), pixel.a);
}

/// Signed OKLab, so even a negative primary survives a mixer adjustment.
/// Each band's fourth component is its centre in degrees, starting at red.
[[stitchable]] float4 jnlColorMixer(
    coreimage::sample_t pixel,
    float4 red, float4 orange, float4 yellow, float4 green,
    float4 aqua, float4 blue, float4 purple, float4 magenta,
    float4 bounds, float4 aperture, float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;
    float3 c = pixel.rgb;
    if (max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)) < 1e-6) return pixel;
    float3 lms = float3(dot(c, float3(0.41222147, 0.53633254, 0.05144599)),
                        dot(c, float3(0.21190350, 0.68069955, 0.10739696)),
                        dot(c, float3(0.08830246, 0.28171884, 0.62997870)));
    float3 root = sign(lms) * pow(abs(lms), float3(1.0 / 3.0));
    float light = dot(root, float3(0.21045426, 0.79361779, -0.00407205));
    float a = dot(root, float3(1.97799850, -2.42859221, 0.45059371));
    float b = dot(root, float3(0.02590404, 0.78277177, -0.80867577));
    float angle = atan2(b, a) * (180.0 / M_PI_F);
    if (angle < red.w) angle += 360.0;
    float4 lo = red;
    float4 hi = orange;
    if (angle > orange.w) { lo = orange; hi = yellow; }
    if (angle > yellow.w) { lo = yellow; hi = green; }
    if (angle > green.w) { lo = green; hi = aqua; }
    if (angle > aqua.w) { lo = aqua; hi = blue; }
    if (angle > blue.w) { lo = blue; hi = purple; }
    if (angle > purple.w) { lo = purple; hi = magenta; }
    if (angle > magenta.w) { lo = magenta; hi = red; hi.w += 360.0; }
    float3 v = mix(lo.xyz, hi.xyz, smoothstep(lo.w, hi.w, angle)) * smoothstep(0.0, 0.04, length(float2(a, b)));
    if (all(v == float3(0))) return pixel;
    float theta = v.x * (M_PI_F / 6.0);
    float x = (cos(theta) * a - sin(theta) * b) * (1.0 + v.y);
    float y = (sin(theta) * a + cos(theta) * b) * (1.0 + v.y);
    float z = light + v.z * 0.2;
    float3 r = float3(z + 0.39633778 * x + 0.21580376 * y,
                      z - 0.10556135 * x - 0.06385417 * y,
                      z - 0.08948418 * x - 1.29148555 * y);
    float3 u = r * r * r;
    return float4(dot(u, float3(4.07674166, -3.30771159, 0.23096993)),
                  dot(u, float3(-1.26843800, 2.60975740, -0.34131940)),
                  dot(u, float3(-0.00419609, -0.70341861, 1.70761470)), pixel.a);
}

/// Shadow/midtone/highlight tint wheels, weighted by perceptual luma.
[[stitchable]] float4 jnlThreeWayGrade(
    coreimage::sample_t pixel,
    float4 shadows,
    float4 midtones,
    float4 highlights,
    float4 bounds,
    float4 aperture,
    float preserveSprockets,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (preserveSprockets > 0.5 && jnl::outsideAperture(uv, aperture)) {
        return pixel;
    }

    float3 linear = max(pixel.rgb, float3(0.0));
    float3 perceptual = jnl::encodeSRGB(linear);
    float luma = clamp(dot(perceptual, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
    float shadowWeight = (1.0 - luma) * (1.0 - luma);
    float midtoneWeight = 4.0 * luma * (1.0 - luma);
    float highlightWeight = luma * luma;
    perceptual += shadows.rgb * shadows.a * shadowWeight * 0.18;
    perceptual += midtones.rgb * midtones.a * midtoneWeight * 0.18;
    perceptual += highlights.rgb * highlights.a * highlightWeight * 0.18;
    perceptual = clamp(perceptual, 0.0, 1.0);
    return float4(jnl::decodeSRGB(perceptual), pixel.a);
}

/// Black and white behind a lens filter: one weighted sum of linear light.
[[stitchable]] float4 jnlMonochrome(
    coreimage::sample_t pixel,
    float4 weights,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;
    return float4(float3(max(0.0, dot(pixel.rgb, weights.rgb))), pixel.a);
}

/// Toning and paper colour of a black-and-white print; see MonochromePrint.
[[stitchable]] float4 jnlPrintToning(
    coreimage::sample_t pixel,
    float4 tint,
    float4 balance,
    float4 paper,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;

    float3 perceptual = jnl::encodeSRGB(max(pixel.rgb, float3(0.0)));
    float luma = clamp(dot(perceptual, float3(0.2126, 0.7152, 0.0722)), 0.0, 1.0);
    perceptual *= 1.0 - tint.a * (1.0 - luma) * (1.0 - luma);
    perceptual += tint.rgb * (luma * (1.0 - luma) * (balance.x + balance.y * luma));
    perceptual = max(perceptual * paper.rgb, float3(0.0));
    return float4(jnl::decodeSRGB(perceptual), pixel.a);
}

/// Replaces everything outside the aperture with the border or paper matte,
/// classified from the undeveloped source.
[[stitchable]] float4 jnlFilmEdge(
    coreimage::sample_t developed,
    coreimage::sample_t source,
    float4 bounds,
    float4 aperture,
    float4 borderColor,
    float4 paperColor,
    float4 clearFilm,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (uv.x >= aperture.x && uv.x <= aperture.x + aperture.z &&
        uv.y >= aperture.y && uv.y <= aperture.y + aperture.w) {
        return developed;
    }

    float3 linear = max(source.rgb, float3(0.0));
    float3 matte = jnl::illuminatedHole(linear, clearFilm.rgb) ? paperColor.rgb : borderColor.rgb;
    return float4(matte, developed.a);
}

/// Per-channel gains from a sampled neutral, applied in sRGB-encoded space.
[[stitchable]] float4 jnlNeutralWhiteBalance(
    coreimage::sample_t pixel,
    float4 gains,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;

    float3 linear = max(pixel.rgb, float3(0.0));
    float3 perceptual = jnl::encodeSRGB(linear);
    perceptual = clamp(perceptual * gains.rgb, 0.0, 1.0);
    return float4(jnl::decodeSRGB(perceptual), pixel.a);
}

inline float4 localTone(float4 pixel, float weight, float4 tone, float tint, float skinProtection, float linearExposure) {
    if (linearExposure > 0.5) {
        // Only the skin classifier needs a bounded copy of the unedited pixel.
        float colorWeight = weight;
        if (skinProtection > 0.0) {
            float3 original = jnl::encodeSRGB(clamp(pixel.rgb, 0.0, 1.0));
            colorWeight *= 1.0 - clamp(skinProtection, 0.0, 1.0) * jnl::skin(original);
        }
        float3 exposed = pixel.rgb * pow(2.0, clamp(tone.x, -4.0, 4.0) * weight);
        float3 color = copysign(jnl::encodeSRGB(abs(exposed)), exposed);
        float contrast = 1.0 + clamp(tone.y, -1.0, 1.0) * weight;
        color = (color - float3(0.5)) * contrast + float3(0.5);
        float warmth = clamp(tone.w, -1.0, 1.0) * colorWeight * 0.12;
        float magenta = clamp(tint, -1.0, 1.0) * colorWeight * 0.08;
        color += float3(warmth + magenta * 0.5, -magenta, -warmth + magenta * 0.5);
        float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
        color = float3(luma) + (color - float3(luma)) * (1.0 + clamp(tone.z, -1.0, 1.0) * colorWeight);
        return float4(copysign(jnl::decodeSRGB(abs(color)), color), pixel.a);
    }

    // Keep the pre-0.22 arithmetic and clipping intact for saved masks.
    float3 linear = max(pixel.rgb, float3(0.0));
    float3 color = jnl::encodeSRGB(linear);
    float colorWeight = weight * (1.0 - clamp(skinProtection, 0.0, 1.0) * jnl::skin(color));

    color *= pow(2.0, clamp(tone.x, -2.0, 2.0) * weight);
    float contrast = 1.0 + clamp(tone.y, -1.0, 1.0) * weight;
    color = (color - float3(0.5)) * contrast + float3(0.5);
    float warmth = clamp(tone.w, -1.0, 1.0) * colorWeight * 0.12;
    float magenta = clamp(tint, -1.0, 1.0) * colorWeight * 0.08;
    color += float3(warmth + magenta * 0.5, -magenta, -warmth + magenta * 0.5);
    float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
    color = float3(luma) + (color - float3(luma)) * (1.0 + clamp(tone.z, -1.0, 1.0) * colorWeight);
    color = clamp(color, 0.0, 1.0);
    return float4(jnl::decodeSRGB(color), pixel.a);
}

/// One feathered radial mask: exposure, contrast, saturation, temperature and
/// tint, with colour edits optionally held back on skin.
[[stitchable]] float4 jnlLocalTone(
    coreimage::sample_t pixel,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    float4 ellipse,
    float feather,
    float4 tone,
    float tint,
    float skinProtection,
    float linearExposure,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;

    float2 delta = (uv - ellipse.xy) / max(ellipse.zw, float2(0.015));
    float distance = length(delta);
    if (distance >= 1.0) return pixel;
    float innerEdge = 1.0 - clamp(feather, 0.0, 1.0);
    float weight = distance <= innerEdge || feather <= 0.000001
        ? 1.0
        : jnl::smooth((1.0 - distance) / feather);

    return localTone(pixel, weight, tone, tint, skinProtection, linearExposure);
}

/// Accumulate one component against the same input for the entire mask.
/// The red channel holds coverage, independent of the photo's alpha.
[[stitchable]] float4 jnlMaskPart(
    coreimage::sample_t pixel, coreimage::sample_t previous, float4 bounds,
    float4 shape, float4 sampleRange, float4 mode, coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    float value;
    if (mode.x < 0.5) {
        float d = length((uv - shape.xy) / max(shape.zw, float2(0.015)));
        value = d >= 1.0 ? 0.0 : mode.y <= 0.000001 ? 1.0 : jnl::smooth((1.0 - d) / mode.y);
    } else if (mode.x < 1.5) {
        float2 scale = float2(bounds.z / bounds.w, 1.0);
        float2 axis = (shape.zw - shape.xy) * scale;
        value = clamp(1.0 - dot((uv - shape.xy) * scale, axis) / max(1e-10, dot(axis, axis)), 0.0, 1.0);
    } else {
        float3 delta = jnl::encodeSRGB(clamp(pixel.rgb, 0.0, 1.0)) - sampleRange.rgb;
        float distance = mode.x < 2.5 ? abs(dot(delta, float3(0.2126, 0.7152, 0.0722))) : sqrt(dot(delta, delta) / 3.0);
        value = jnl::smooth(1.0 - distance / sampleRange.w);
    }
    float coverage = mode.z > 0.5 ? previous.r * (1.0 - value) : max(previous.r, value);
    return float4(coverage, 0.0, 0.0, 1.0);
}

[[stitchable]] float4 jnlMaskedTone(
    coreimage::sample_t pixel, coreimage::sample_t mask, float4 bounds, float4 aperture,
    float4 options, float4 tone, float tint, float skinProtection, coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (options.x > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;
    float weight = (options.y > 0.5 ? 1.0 - mask.r : mask.r) * options.z;
    return weight <= 0.0 ? pixel : localTone(pixel, weight, tone, tint, skinProtection, options.w);
}

/// Puts the result of the tone curves into the picture area. The curve table
/// only covers black to white. Light outside keeps its distance where the curve
/// ends in that corner (`below` and `above` are 0 or 1 for each channel).
/// `ToneTable` in JNLRender does the same on Windows.
[[stitchable]] float4 jnlToneCurve(
    coreimage::sample_t pixel,
    coreimage::sample_t curved,
    float4 below,
    float4 above,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return pixel;
    float3 rest = pixel.rgb - clamp(pixel.rgb, 0.0, 1.0);
    return float4(curved.rgb + min(rest, 0.0) * below.rgb + max(rest, 0.0) * above.rgb, pixel.a);
}

/// Restores the original colour on skin after a creative look.
[[stitchable]] float4 jnlSkinProtection(
    coreimage::sample_t originalPixel,
    coreimage::sample_t transformedPixel,
    float strength,
    float4 bounds,
    float4 aperture,
    float limitToAperture,
    coreimage::destination dest
) {
    float2 uv = (dest.coord() - bounds.xy) / bounds.zw;
    if (limitToAperture > 0.5 && jnl::outsideAperture(uv, aperture)) return transformedPixel;

    // Classification uses a bounded perceptual copy, while the actual blend
    // stays in the extended linear working space. This preserves LUT values
    // below zero or above one for wide-gamut/16-bit output.
    float3 originalLinear = clamp(originalPixel.rgb, 0.0, 1.0);
    float3 original = jnl::encodeSRGB(originalLinear);
    float restore = clamp(strength, 0.0, 1.0) * jnl::skin(original);
    float3 outputLinear = mix(transformedPixel.rgb, originalPixel.rgb, restore);
    return float4(outputLinear, transformedPixel.a);
}

/// Multiplies the source by the interpolated flat-field gain grid.
[[stitchable]] float4 jnlFlatField(
    coreimage::sample_t source,
    coreimage::sample_t gain
) {
    // Deliberately retain extended linear values. Density development and the
    // selected output format decide later where clipping belongs.
    return float4(source.rgb * max(gain.rgb, float3(0.0)), source.a);
}

/// Match the old RGBAh intermediate's round-toward-zero texture store.
/// A half cast can round away from zero; back off one half ULP in that case.
[[stitchable]] float4 jnlHealBackground(coreimage::sample_t scan) {
    half4 rounded = half4(scan);
    ushort4 bits = as_type<ushort4>(rounded);
    return float4(as_type<half4>(select(bits, bits - 1, abs(float4(rounded)) > abs(scan))));
}

/// A downstream warp can sample between pixels. Never interpolate a
/// repaired page with the transparent texels of an unmapped neighbour.
[[stitchable]] float4 jnlHealReplace(
    coreimage::sample_t scan, coreimage::sample_t repair,
    coreimage::sample_t a, coreimage::sample_t b,
    coreimage::sample_t c, coreimage::sample_t d
) {
    return min(min(a.r, b.r), min(c.r, d.r)) > 0.5f ? repair : scan;
}

/// Chroma-only grain suppression. The host supplies four one-pixel shifted
/// samples so the kernel stays compatible with Core Image's stitchable API.
[[stitchable]] float4 jnlChromaNoise(
    coreimage::sample_t pixel,
    coreimage::sample_t left,
    coreimage::sample_t right,
    coreimage::sample_t up,
    coreimage::sample_t down,
    float strength
) {
    float amount = clamp(strength, 0.0, 1.0) * 0.72;
    if (amount <= 0.0) return pixel;
    const float3 weights = float3(0.2126, 0.7152, 0.0722);
    float centreLuma = dot(pixel.rgb, weights);
    float3 centreChroma = pixel.rgb - centreLuma;
    float3 average = float3(0.0);
    float totalWeight = 0.0;
    float4 samples[4] = { left, right, up, down };
    for (uint i = 0; i < 4; ++i) {
        float neighbourLuma = dot(samples[i].rgb, weights);
        float3 chroma = samples[i].rgb - neighbourLuma;
        float edge = max(abs(neighbourLuma - centreLuma), max(max(abs(chroma.r - centreChroma.r), abs(chroma.g - centreChroma.g)), abs(chroma.b - centreChroma.b)));
        float neighbourWeight = max(0.0, 1.0 - edge / 0.12);
        average += chroma * neighbourWeight;
        totalWeight += neighbourWeight;
    }
    if (totalWeight <= 0.0) return pixel;
    average /= totalWeight;
    return float4(centreLuma + mix(centreChroma, average, amount), pixel.a);
}

/// Output sharpening, part one: gamma 2 luminance of the finished pixels.
/// `Sharpener` in JNLRender does the same steps on Windows.
[[stitchable]] float4 jnlOutputLuma(coreimage::sample_t pixel) {
    float y = sqrt(max(0.0, dot(pixel.rgb, float3(0.2126, 0.7152, 0.0722))));
    return float4(float3(y), 1.0);
}

/// Output sharpening, part two: scales each pixel by how far its luminance
/// stands out from the blurred copy. Grain-sized detail is left alone.
[[stitchable]] float4 jnlOutputSharpen(
    coreimage::sample_t pixel,
    coreimage::sample_t luma,
    coreimage::sample_t blurred,
    float amount,
    float grain,
    float limit
) {
    float y = luma.r;
    float detail = y - blurred.r;
    float kept = detail * detail / (detail * detail + grain * grain);
    float edge = amount * detail * kept;
    float step = edge / (1.0 + abs(edge) / limit);
    float sharpened = max(0.0, y + step);
    float gain = (sharpened * sharpened + 1e-4) / (y * y + 1e-4);
    return float4(pixel.rgb * gain, pixel.a);
}
