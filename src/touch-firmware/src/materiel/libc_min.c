// SPDX-License-Identifier: GPL-3.0-or-later
// The only two library functions the compiler may call on its own (copies and zeroing).
#include <stddef.h>
#include <stdint.h>

void *memcpy(void *d, const void *s, size_t n) {
    uint8_t *dd = d; const uint8_t *ss = s;
    while (n--) *dd++ = *ss++;
    return d;
}

void *memset(void *d, int v, size_t n) {
    uint8_t *dd = d;
    while (n--) *dd++ = (uint8_t)v;
    return d;
}
