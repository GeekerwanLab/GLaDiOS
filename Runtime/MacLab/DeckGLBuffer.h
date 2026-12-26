// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <stdint.h>
#include <stddef.h>

// A Metal plug-in may also link an unused desktop OpenGL backend. The
// desktop whole-buffer mapping API corresponds to the ES range form.
// Never create a GL context or invent a buffer when there is none.
typedef void (*DeckGLQuery)(uint32_t, uint32_t, int32_t *);
typedef void *(*DeckGLMapRange)(uint32_t, intptr_t, intptr_t, uint32_t);

static void *DeckMapBufferRange(DeckGLQuery query, DeckGLMapRange map, uint32_t target, uint32_t access) {
    if (!query || !map) return NULL;
    enum { bufferSize = 0x8764, readOnly = 0x88B8, writeOnly = 0x88B9, readWrite = 0x88BA,
           readBit = 1, writeBit = 2 };
    uint32_t flags;
    switch (access) {
        case readOnly: flags = readBit; break;
        case writeOnly: flags = writeBit; break;
        case readWrite: flags = readBit | writeBit; break;
        default: return NULL;
    }
    int32_t size = 0;
    query(target, bufferSize, &size);
    return size > 0 ? map(target, 0, size, flags) : NULL;
}
