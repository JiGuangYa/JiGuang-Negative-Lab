#pragma once
#include <stdint.h>

// Finished photos for other programs. `paths` is a list of absolute UTF-16
// paths, each ended by a NUL and the list by another one. Every function
// needs a thread with COM initialised as an STA.

// Grows whenever any program changes the clipboard. Thread-safe.
uint32_t jnl_share_revision(void);
// Replaces the clipboard with these files, and for one file also with its
// picture. Leaves the clipboard alone if anything fails before.
int32_t jnl_share_copy(const uint16_t *paths);

// Drags the files out of the active window as copies. Returns at once; the drag runs in
// a message of its own, because it does not return before the button is up.
// `done` is then called once on the same thread: 0 dropped, 1 cancelled,
// 2 the button was already up, or a failed HRESULT. After an error returned
// here it is not called. Needs a thread with OLE initialised.
typedef void (*jnl_share_done)(void *context, int32_t outcome);
int32_t jnl_share_drag(const uint16_t *paths, jnl_share_done done, void *context);
/// 1 while the pointer is over a window of another program.
int32_t jnl_share_pointer_outside(void);
// The file list a program finds when such a drag is dropped on it, as CF_HDROP
// memory that the caller frees. Everything of a drag but the mouse.
int32_t jnl_share_dragged_files(const uint16_t *paths, void **memory);

// The formats behind it, as movable global memory (HGLOBAL) that the caller
// frees: a CF_HDROP list, and a CF_DIB with 24 bits per pixel.
int32_t jnl_share_file_list(const uint16_t *paths, void **memory);
int32_t jnl_share_picture(const uint16_t *path, void **memory);
