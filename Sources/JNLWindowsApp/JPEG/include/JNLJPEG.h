#pragma once
#include <stdint.h>

int32_t jnl_jpeg(const uint8_t *rgba, uint32_t width, uint32_t height,
                 float quality, uint8_t **output, uint32_t *length);
void jnl_jpeg_free(void *data);
