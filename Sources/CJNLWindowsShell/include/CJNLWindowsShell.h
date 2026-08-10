#ifndef CJNL_WINDOWS_SHELL_H
#define CJNL_WINDOWS_SHELL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t (*JNLProcessFileCallback)(
    const char *utf8_path,
    char *utf8_summary,
    size_t summary_capacity,
    uint8_t **preview_rgba,
    uint32_t *preview_width,
    uint32_t *preview_height,
    size_t *preview_length
);

typedef void (*JNLReleasePreviewCallback)(uint8_t *preview_rgba);

/// Runs the native Win32 JNL shell and blocks until its main window is closed.
/// Swift owns decoding/development; the shell copies the returned RGBA preview
/// into a GDI bitmap before invoking the supplied release callback.
int32_t jnl_windows_run(
    JNLProcessFileCallback callback,
    JNLReleasePreviewCallback release_preview
);

/// Creates and destroys the native window without showing it. This is used by
/// Windows CI to exercise class registration and child-control creation.
int32_t jnl_windows_shell_smoke_test(void);

#ifdef __cplusplus
}
#endif

#endif
