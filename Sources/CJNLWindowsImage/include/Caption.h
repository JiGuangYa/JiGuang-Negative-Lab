#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/// Draws one line of UTF-16 text in Segoe UI. Rows run from the top, one byte
/// of coverage per pixel. Release the buffer with `jnl_text_free`.
int32_t jnl_text_mask(const uint16_t *text, uint32_t length, double size, int32_t emphasized,
                      uint8_t **coverage, uint32_t *width, uint32_t *height, uint32_t *ascent);
void jnl_text_free(uint8_t *coverage);

#ifdef __cplusplus
}
#endif
