#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct JNLVideoWriter JNLVideoWriter;
int32_t jnl_video_create(const uint16_t *path, uint32_t width, uint32_t height, uint32_t frame_rate, JNLVideoWriter **writer);
int32_t jnl_video_write(JNLVideoWriter *writer, const uint8_t *rgba, uint32_t bytes, int64_t presentation_time, int64_t duration);
int32_t jnl_video_commit(JNLVideoWriter *writer);
void jnl_video_close(JNLVideoWriter *writer);
/// Decodes a finished file through Media Foundation Source Reader. Returns
/// S_OK only when the video dimensions, frame count and audio absence match.
int32_t jnl_video_probe(const uint16_t *path, uint32_t width, uint32_t height,
                        uint32_t frames, int32_t *has_audio, int32_t *decoded_frames);

#ifdef __cplusplus
}
#endif
