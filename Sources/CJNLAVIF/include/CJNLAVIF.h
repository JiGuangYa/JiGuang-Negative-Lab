#ifndef JNL_AVIF_H
#define JNL_AVIF_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Encodes one bounded RGBA raster into an AVIF byte buffer.
///
/// `bits` is 8 or 10. The input is tightly packed RGBA with one unsigned
/// sample per channel. Eight-bit input uses one byte per sample. Ten-bit input
/// uses a little-endian 16-bit full-range sample (0..65535), which this adapter
/// quantizes to the AVIF 0..1023 domain. Metadata buffers are optional. The
/// returned byte buffer belongs to the caller and must be released with
/// `jnl_avif_free`.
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
);

void jnl_avif_free(void *buffer);

#ifdef __cplusplus
}
#endif

#endif
