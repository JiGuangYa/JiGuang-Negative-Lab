#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// All pointers and COM objects stay on the calling thread from open to close.
// Width/height describe the returned raster, native dimensions never shrink.
typedef struct {
    uint32_t nativeWidth, nativeHeight, width, height, orientation, infrared;
    char make[256], model[256], lens[256], serial[256], lensSerial[256], date[64];
    double focal, aperture, shutter, iso;
    char rating[16], label[64];
    void *handle;
} JNLScan;

// Synchronous visitor. TIFF numeric payloads are normalized to little-endian.
typedef void (*JNLTagVisitor)(void *, int, uint16_t, uint16_t, uint32_t, const uint8_t *, size_t);
void jnl_camera_tags(const uint16_t *path, void *context, JNLTagVisitor visit);
void jnl_exif(const uint16_t *path, JNLScan *scan);
int32_t jnl_scan_open(const uint16_t *path, uint32_t limit, JNLScan *scan);
int32_t jnl_scan_read(JNLScan *scan, float *pixels, float *infrared);
void jnl_scan_close(JNLScan *scan);
// The JPEG bytes stay alive and unchanged through close, on the same thread.
int32_t jnl_proof_open(const uint8_t *jpeg, uint32_t count, JNLScan *scan);
int32_t jnl_proof_read(JNLScan *scan, uint32_t left, uint32_t top, uint32_t width, uint32_t height, float *pixels);
int32_t jnl_raw_open(const uint16_t *path, uint32_t limit, JNLScan *scan);
int32_t jnl_raw_read(JNLScan *scan, float *pixels, uint8_t *clipping, int legacy, int legacyDNGPreview);
void jnl_raw_close(JNLScan *scan);
const char *jnl_raw_error(int32_t status);

#ifdef __cplusplus
}
#endif
