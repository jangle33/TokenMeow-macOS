#include "CUsage.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <zstd.h>

enum { chunk = 128 * 1024, limit = 8 * 1024 * 1024 };

typedef struct {
    uint8_t *partial;
    size_t count, capacity;
    bool oversized;
    TMLine emit;
    void *context;
    int64_t *complete;
    uint64_t *decoded;
} Lines;

static int consume(Lines *lines, const uint8_t *bytes, size_t length) {
    while (length) {
        const uint8_t *nl = memchr(bytes, '\n', length);
        size_t n = nl ? (size_t)(nl - bytes) : length;
        *lines->decoded += n + (nl != NULL);
        if (nl && !lines->count) {
            lines->emit(lines->context, bytes, n, false);
        } else {
            size_t take = n > limit - lines->count ? limit - lines->count : n;
            if (take < n) lines->oversized = true;
            if (take + lines->count > lines->capacity) {
                size_t size = (take + lines->count) * 2;
                if (size > limit) size = limit;
                uint8_t *p = realloc(lines->partial, size);
                if (!p) return 1;
                lines->partial = p;
                lines->capacity = size;
            }
            if (take) memcpy(lines->partial + lines->count, bytes, take);
            lines->count += take;
            if (nl) {
                lines->emit(lines->context, lines->partial, lines->count, lines->oversized);
                lines->count = 0;
                lines->oversized = false;
            }
        }
        if (!nl) break;
        *lines->complete = (int64_t)*lines->decoded;
        bytes += n + 1;
        length -= n + 1;
    }
    return 0;
}

int tm_scan(int fd, bool compressed, int64_t length, TMLine callback, void *context,
            int64_t *completeBytes, uint64_t *decodedBytes) {
    *completeBytes = 0;
    *decodedBytes = 0;
    Lines lines = {.emit = callback, .context = context, .complete = completeBytes, .decoded = decodedBytes};
    ZSTD_DCtx *decoder = compressed ? ZSTD_createDCtx() : NULL;
    uint8_t *in = malloc(chunk), *out = compressed ? malloc(chunk) : NULL;
    int rc = 1;
    size_t remaining = 1;
    if (!in || (compressed && (!out || !decoder))) goto done;
    if (compressed && ZSTD_isError(ZSTD_DCtx_setParameter(decoder, ZSTD_d_windowLogMax, 27))) goto done;
    while (length > 0) {
        ssize_t n = read(fd, in, length > chunk ? chunk : (size_t)length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) goto done;
        length -= n;
        if (!compressed) {
            if (consume(&lines, in, (size_t)n)) goto done;
            continue;
        }
        ZSTD_inBuffer input = {in, (size_t)n, 0};
        while (input.pos < input.size) {
            ZSTD_outBuffer output = {out, chunk, 0};
            remaining = ZSTD_decompressStream(decoder, &output, &input);
            if (ZSTD_isError(remaining)) { rc = 2; goto done; }
            if (consume(&lines, out, output.pos)) goto done;
        }
    }
    rc = compressed && remaining ? 2 : 0;
done:
    free(lines.partial);
    free(in);
    free(out);
    ZSTD_freeDCtx(decoder);
    return rc;
}
