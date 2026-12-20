#pragma once
#include <stdint.h>
typedef struct JNLHTTP JNLHTTP;
uint32_t jnl_http_open(const uint16_t *url, int timeout, uint32_t offset, uint32_t total,
                       JNLHTTP **connection, uint32_t *status);
uint32_t jnl_http_read(JNLHTTP *connection, uint8_t *buffer, uint32_t capacity, uint32_t *count);
void jnl_http_close(JNLHTTP *connection);
int jnl_sha256(const uint8_t *data, uint32_t length, uint8_t *digest);
uint32_t jnl_file_version(const uint16_t *path, uint16_t *numbers);
void *jnl_lock_installer(const uint16_t *path);
void jnl_unlock_installer(void *file);
uint32_t jnl_install(const uint16_t *path, int restart);
