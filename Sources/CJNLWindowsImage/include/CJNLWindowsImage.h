#ifndef CJNL_WINDOWS_IMAGE_H
#define CJNL_WINDOWS_IMAGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Decodes the first frame through Windows Imaging Component into straight
/// 8-bit RGBA pixels. The returned buffer must be released with
/// `jnl_wic_free`. The return value is an HRESULT represented as `int32_t`.
int32_t jnl_wic_decode_rgba8(
    const char *utf8_path,
    uint8_t **pixels,
    uint32_t *width,
    uint32_t *height,
    size_t *length
);

void jnl_wic_free(void *buffer);

/// Little CMS 2.18 proof transform for a completed preview. `mask` receives
/// one byte per RGBA pixel and is set to 1 for colors outside the printer
/// gamut. The function returns zero on success.
int32_t jnl_lcms_softproof_rgba8(const uint8_t *src, uint8_t *dst, uint8_t *mask,
                                 size_t pixels, const uint8_t *profile, size_t profileLength,
                                 const uint8_t *inputProfile, size_t inputProfileLength,
                                 int32_t intent);

#ifdef __cplusplus
}
#endif

#endif
#include "Scan.h"
#include "Encoder.h"
#include "Caption.h"
#include "VideoEncoder.h"
