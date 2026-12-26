#pragma once
#include <stdint.h>
#include <stddef.h>

// All calls (including callbacks) run on the window STA. Text is UTF-16.
// The callback borrows its arguments until return. Never pump a modal
// loop from WebView2 Invoke: interactive requests are posted to the HWND.
typedef void (*JNLNotify)(void *context, const char *event, const uint16_t *text, void *request);
int32_t jnl_run(int32_t mode, int32_t devtools, const uint16_t *output,
                const uint16_t *openPathsJSON, void *context, JNLNotify notify);
int32_t jnl_post(const uint16_t *json);
void jnl_browser_ready(void);
void jnl_ready(void);
void jnl_report_error(const uint16_t *message);
void jnl_finish(int32_t success);
void jnl_free(void *memory);

typedef struct {
    int32_t mode, dark, highContrast, transparency, animations, mica, fullscreen;
    uint32_t accent;
    int32_t textScale; /* percent, from the accessibility settings */
} JNLTheme;
JNLTheme jnl_theme(void);
int32_t jnl_set_theme(int32_t mode);
// 0 follows Windows, then zh-Hans, en, zh-Hant and ja. Used from the next start.
int32_t jnl_set_language(int32_t language);
// Starts JNL again: the new process gets "--after <process id>" and waits for
// this one to end, since two of them would share one library.
int32_t jnl_restart(void);
void jnl_wait_for_exit(uint32_t process);
int32_t jnl_window(int32_t action);
int32_t jnl_taskbar(int32_t state, int32_t percent, int32_t count);
int32_t jnl_reveal(const uint16_t *path);
int32_t jnl_external(const uint16_t *url);
// Opens a double-NUL-terminated list of files in a program (.exe).
int32_t jnl_open_with(const uint16_t *program, const uint16_t *files);
// A printer with its paper in millimetres and the edges it cannot reach.
typedef struct {
    void *dc;
    double width, height, left, top, right, bottom;
} JNLPrinter;
// Shows the print dialog and opens a document. S_FALSE when cancelled.
int32_t jnl_print_begin(const uint16_t *title, JNLPrinter *printer);
// These two may run on any thread, one at a time. The place is in
// millimetres from the corner of the paper. The end closes the printer.
int32_t jnl_print_page(void *dc, const uint8_t *rgba, int32_t width, int32_t height,
                       double left, double top, double wide, double high);
int32_t jnl_print_end(void *dc, int32_t complete);
int32_t jnl_clipboard_write(const uint16_t *text);
// The following return owned strings. Free with jnl_free. Dialog results
// are double-NUL-terminated lists, NULL on cancellation.
int32_t jnl_clipboard_read(uint16_t **text);
int32_t jnl_path(int32_t kind, uint16_t **path);
int32_t jnl_dialog(int32_t kind, const uint16_t *name, const uint16_t *filter,
                   uint16_t **paths);
int32_t jnl_can_share(void);
int32_t jnl_buffer_create(size_t size, void **handle, void **bytes);
int32_t jnl_buffer_post(void *handle, const uint16_t *metadata);
void jnl_buffer_release(void *handle);
int32_t jnl_pixel_response(void *request, const void *data, size_t size);
int32_t jnl_version(uint16_t **version);

// The displays as "id\tname\t1" lines, 1 for the one with the main window.
// The id stays the same when a display is connected again.
int32_t jnl_displays(uint16_t **list);
// The display for the photo window that the page opens under its own name.
// Moves an open one there. NULL closes it.
int32_t jnl_second_display(const uint16_t *id);

// Thread-safe signal. No application data is embedded in the window message.
void jnl_wake(void);
void jnl_attention(void);
// Any thread. Whether a window of this process is in the foreground.
int32_t jnl_in_front(void);
// The words of a notification, by the key of their message ("shell.exported").
int32_t jnl_notice_text(const uint16_t *key, uint16_t **text);
// Shows a silent notification in place of the last one. It goes when the
// window comes to the front; a click brings it there and sends "noticeOpened".
int32_t jnl_notify(const uint16_t *text);
void jnl_keep_awake(int32_t active);
// Thread-safe. Whether Windows is about to run out of physical memory.
int32_t jnl_memory_is_short(void);
