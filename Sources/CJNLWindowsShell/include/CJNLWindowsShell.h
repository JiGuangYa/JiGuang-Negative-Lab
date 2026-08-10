#ifndef CJNL_WINDOWS_SHELL_H
#define CJNL_WINDOWS_SHELL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t (*JNLAnalyzeFileCallback)(
    const char *utf8_path,
    char *utf8_summary,
    size_t summary_capacity
);

/// Runs the first native Win32 JNL shell and blocks until its main window is
/// closed. Selecting a file invokes the supplied Swift analysis callback.
int32_t jnl_windows_run(JNLAnalyzeFileCallback callback);

/// Creates and destroys the native window without showing it. This is used by
/// Windows CI to exercise class registration and child-control creation.
int32_t jnl_windows_shell_smoke_test(void);

#ifdef __cplusplus
}
#endif

#endif
