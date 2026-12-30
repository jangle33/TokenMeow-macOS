#pragma once
#include <sqlite3.h>
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// Return 0 on success, 1 for read failure and 2 for corrupt/incomplete compressed data.
// The callback borrows a single line. For an oversized line, it gets a prefix and oversized=true.
typedef void (*TMLine)(void *, const uint8_t *, size_t, bool);
int tm_scan(int fd, bool compressed, int64_t length, TMLine callback, void *context,
            int64_t *completeBytes, uint64_t *decodedBytes);
