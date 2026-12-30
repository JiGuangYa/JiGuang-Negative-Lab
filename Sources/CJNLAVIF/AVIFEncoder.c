#include "CJNLAVIF.h"

#include <avif/avif.h>
#include <stdlib.h>
#include <string.h>

static int32_t jnl_avif_status(avifResult result) {
    return result == AVIF_RESULT_OK ? 0 : -(int32_t)result;
}

int32_t jnl_avif_encode_rgba(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height,
    int bits,
    int grayscale,
    float quality,
    const uint8_t *icc,
    size_t icc_length,
    const uint8_t *exif,
    size_t exif_length,
    const uint8_t *xmp,
    size_t xmp_length,
    uint8_t **output,
    size_t *output_length
) {
    if (!rgba || !output || !output_length || !width || !height ||
        (bits != 8 && bits != 10) || width > 16384 || height > 16384 ||
        (uint64_t)width * (uint64_t)height > AVIF_DEFAULT_IMAGE_SIZE_LIMIT) {
        return -1;
    }
    *output = NULL;
    *output_length = 0;

    // Always encode YUV 4:4:4 (neutral U/V midpoint for grayscale). Windows
    // WIC mishandles monochrome YUV 4:0:0 AV1 streams by decoding non-neutral
    // chroma (dropping blue to zero), whereas neutral 4:4:4 with a matching
    // sRGB ICC profile decodes neutrally and matches grayscale TIFF on both
    // macOS ImageIO and Windows Photos/WIC.
    avifImage *image = avifImageCreate(width, height, bits, AVIF_PIXEL_FORMAT_YUV444);
    if (!image) return -2;
    // The embedded ICC profile ('prof') is authoritative for primaries and
    // transfer curve (including Adobe RGB which has no CICP code).
    // Declare the exact BT.601 full-range YUV matrix used by avifImageRGBToYUV
    // so decoders never guess BT.709 for HD images.
    image->colorPrimaries = AVIF_COLOR_PRIMARIES_UNSPECIFIED;
    image->transferCharacteristics = AVIF_TRANSFER_CHARACTERISTICS_UNSPECIFIED;
    image->matrixCoefficients = AVIF_MATRIX_COEFFICIENTS_BT601;
    image->yuvRange = AVIF_RANGE_FULL;

    avifResult result = AVIF_RESULT_OK;
    if (icc && icc_length) result = avifImageSetProfileICC(image, icc, icc_length);
    if (result != AVIF_RESULT_OK) {
        avifImageDestroy(image);
        return jnl_avif_status(result);
    }
    if (exif && exif_length) result = avifImageSetMetadataExif(image, exif, exif_length);
    if (result != AVIF_RESULT_OK) {
        avifImageDestroy(image);
        return jnl_avif_status(result);
    }
    if (xmp && xmp_length) result = avifImageSetMetadataXMP(image, xmp, xmp_length);
    if (result != AVIF_RESULT_OK) {
        avifImageDestroy(image);
        return jnl_avif_status(result);
    }

    const uint8_t *input = rgba;
    // AVIF's 10-bit RGB API still stores each sample in a native-endian
    // uint16_t. The renderer's 16-bit surface is full-range 0..65535, while
    // libavif expects the 10-bit domain 0..1023 for depth 10. Convert while
    // copying into the tightly packed RGB buffer so both hosts preserve the
    // ramp instead of truncating every other byte or clipping highlights.
    size_t bytes_per_sample = bits > 8 ? 2u : 1u;
    avifRGBImage rgb;
    avifRGBImageSetDefaults(&rgb, image);
    rgb.format = AVIF_RGB_FORMAT_RGB;
    rgb.depth = bits;
    rgb.pixels = (uint8_t *)input;
    // AVIF_RGB_FORMAT_RGB expects three channels. The renderer provides
    // straight RGBA, so discard alpha while preserving every colour sample.
    size_t samples = (size_t)width * (size_t)height;
    uint8_t *rgb_pixels = (uint8_t *)malloc(samples * 3 * bytes_per_sample);
    if (!rgb_pixels) {
        avifImageDestroy(image);
        return -2;
    }
    for (size_t i = 0; i < samples; ++i) {
        const uint8_t *source = rgba + i * 4 * bytes_per_sample;
        if (grayscale) {
            // The host writers have already converted the rendered RGB into
            // the ICCProfile.gray channel.  Keep that colour-managed value
            // instead of applying Rec. 709 weights to whatever output gamut
            // happened to be rendered here.  The AVIF adapter only replicates
            // the neutral channel for libavif's RGB input contract.
            uint16_t luminance = 0;
            if (bits == 10) {
                const uint16_t value = (uint16_t)(source[0] | ((uint16_t)source[1] << 8));
                luminance = (uint16_t)(((uint32_t)value * 1023u + 32767u) / 65535u);
            } else {
                luminance = source[0];
            }
            for (int c = 0; c < 3; ++c) {
                uint8_t *target = rgb_pixels + i * 3 * bytes_per_sample + c * bytes_per_sample;
                if (bits == 10) {
                    memcpy(target, &luminance, sizeof(luminance));
                } else {
                    *target = (uint8_t)luminance;
                }
            }
        } else {
            uint8_t *target = rgb_pixels + i * 3 * bytes_per_sample;
            if (bits == 10) {
                for (int c = 0; c < 3; ++c) {
                    const uint16_t value = (uint16_t)(source[c * 2] | ((uint16_t)source[c * 2 + 1] << 8));
                    const uint16_t sample = (uint16_t)(((uint32_t)value * 1023u + 32767u) / 65535u);
                    memcpy(target + c * bytes_per_sample, &sample, sizeof(sample));
                }
            } else {
                memcpy(target, source, 3 * bytes_per_sample);
            }
        }
    }
    rgb.pixels = rgb_pixels;
    rgb.rowBytes = (uint32_t)((size_t)width * 3 * bytes_per_sample);
    result = avifImageRGBToYUV(image, &rgb);
    free(rgb_pixels);
    if (result != AVIF_RESULT_OK) {
        avifImageDestroy(image);
        return jnl_avif_status(result);
    }

    avifEncoder *encoder = avifEncoderCreate();
    if (!encoder) {
        avifImageDestroy(image);
        return -2;
    }
    encoder->quality = (int)(!(quality >= 0.0f) ? 0 : quality > 1.0f ? 100 : quality * 100.0f + 0.5f);
    encoder->qualityAlpha = encoder->quality;
    encoder->speed = 6;

    avifRWData encoded = AVIF_DATA_EMPTY;
    result = avifEncoderWrite(encoder, image, &encoded);
    if (result == AVIF_RESULT_OK) {
        uint8_t *copy = (uint8_t *)malloc(encoded.size);
        if (!copy) {
            result = AVIF_RESULT_OUT_OF_MEMORY;
        } else {
            memcpy(copy, encoded.data, encoded.size);
            *output = copy;
            *output_length = encoded.size;
        }
    }
    avifRWDataFree(&encoded);
    avifEncoderDestroy(encoder);
    avifImageDestroy(image);
    return jnl_avif_status(result);
}

void jnl_avif_free(void *buffer) {
    free(buffer);
}
