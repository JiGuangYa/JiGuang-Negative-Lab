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

// The formats behind it, as movable global memory (HGLOBAL) that the caller
// frees: a CF_HDROP list, and a CF_DIB with 24 bits per pixel.
int32_t jnl_share_file_list(const uint16_t *paths, void **memory);
int32_t jnl_share_picture(const uint16_t *path, void **memory);
