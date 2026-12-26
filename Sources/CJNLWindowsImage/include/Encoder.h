#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct JNLWriter JNLWriter;
int32_t jnl_writer_create(const uint16_t *path, int kind, uint32_t width, uint32_t height,
                          int bits, int gray, float quality, double resolution, const uint8_t *icc, uint32_t length, JNLWriter **writer);
int32_t jnl_writer_write(JNLWriter *writer, const uint8_t *rgba, uint32_t rows);
int32_t jnl_writer_commit(JNLWriter *writer);
void jnl_writer_close(JNLWriter *writer);

#ifdef __cplusplus
}
#endif
