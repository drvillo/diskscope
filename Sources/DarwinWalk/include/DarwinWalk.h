#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct {
    uint64_t id, logical, allocated;
    int64_t modified;
    uint32_t links, flags, mount, type, length;
    int error, approximate;
    const uint8_t *name; // Valid only until next call or close.
} DWEntry;

typedef struct DWStream DWStream;
int dw_policy(void);
int dw_open(const uint8_t *path, uint64_t expected, int32_t device, int fallback,
            DWStream **out, uint64_t *id, int32_t *actual);
int dw_fallback(DWStream *s);
int dw_next(DWStream *s, DWEntry *entry); // 1 entry, 0 end, negative errno
void dw_close(DWStream *s);
int dw_validate(const uint8_t *path, uint64_t id, int32_t device, int directory);
int dw_decode(const uint8_t *bytes, size_t count, DWEntry *entry);
