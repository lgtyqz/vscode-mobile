#ifndef MOBILE_LINUX_TERMINAL_BRIDGE_H
#define MOBILE_LINUX_TERMINAL_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

int mw_linux_import(const char *archive, const char *destination, char *error, size_t error_size);
int mw_linux_start(const char *root_data, const char *project, const char *socket_prefix,
                   const char *codex_resources, uint16_t columns, uint16_t rows);
size_t mw_linux_read(uint8_t *bytes, size_t capacity, int *exit_code);
int mw_linux_write(const uint8_t *bytes, size_t count);
void mw_linux_resize(uint16_t columns, uint16_t rows);
void mw_linux_close(void);

int mw_linux_command_start(const char *root_data, const char *project, const char *socket_prefix,
                           const char *command);
int mw_linux_command_read(uint8_t *bytes, size_t capacity, int *exit_code);
void mw_linux_command_close(void);

int mw_linux_codex_start(const char *root_data, const char *project, const char *socket_prefix,
                         const char *codex_resources, int api_key);
int mw_linux_codex_write(const uint8_t *bytes, size_t count);
int mw_linux_codex_read(uint8_t *bytes, size_t capacity, int *exit_code);
void mw_linux_codex_close(void);

#endif
