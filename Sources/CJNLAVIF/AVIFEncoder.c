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

    avifPixelFormat pixel_format = grayscale ? AVIF_PIXEL_FORMAT_YUV400 : AVIF_PIXEL_FORMAT_YUV444;
    avifImage *image = avifImageCreate(width, height, bits, pixel_format);
    if (!image) return -2;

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
    size_t bytes_per_sample = (size_t)(bits / 8);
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
            for (int c = 0; c < 3; ++c) {
                memcpy(rgb_pixels + i * 3 * bytes_per_sample + c * bytes_per_sample,
                       source, bytes_per_sample);
            }
        } else {
            memcpy(rgb_pixels + i * 3 * bytes_per_sample, source, 3 * bytes_per_sample);
        }
    }
    rgb.pixels = rgb_pixels;
    rgb.rowBytes = (size_t)width * 3 * bytes_per_sample;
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
    encoder->quality = (int)(quality < 0 ? 0 : quality > 1 ? 100 : quality * 100.0f + 0.5f);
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
