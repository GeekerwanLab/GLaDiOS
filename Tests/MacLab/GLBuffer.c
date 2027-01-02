// SPDX-License-Identifier: GPL-3.0-only
#include <stdio.h>
#include <assert.h>
#include "DeckGLBuffer.h"
#include "Adapters/DeckGLFormat.h"
static uint32_t seen;
static int32_t available;
static void sizeOfBuffer(uint32_t target, uint32_t param, int32_t *out) {
    assert(target == 0x8892 && param == 0x8764);
    *out = available;
}
static void *mapBuffer(uint32_t target, intptr_t start, intptr_t length, uint32_t access) {
    assert(target == 0x8892 && start == 0 && length == available && available > 0);
    seen = access;
    return &seen;
}
static void testFormats(void) {
    const uint32_t core[] = {99, 0x3200, 5, 73, 72, 8, 32, 11, 8, 12, 24, 13, 8, 96, 0};
    const uint32_t legacy[] = {99, 0x1000, 5, 8, 24, 55, 0, 56, 0, 0};
    const uint32_t defaults[] = {80, 5, 14, 0, 0};
    const uint32_t invalid[][6] = {
        {0}, {99, 0x3200, 0}, {5, 99, 0x4100, 0}, {5, 6, 0}, {5, 55, 1, 0}, {5, 56, 2, 0},
        {5, 99, 0x3200, 99, 0x1000, 0}, {5, 7, 1, 0}, {5, 14, 16, 0}, {5, 12, 32, 0}, {5, 58, 0}
    };
    assert(!DeckGLWindowProfile(NULL, 64));
    for (size_t n = 0; n < sizeof(core) / sizeof(*core); ++n) assert(!DeckGLWindowProfile(core, n));
    assert(DeckGLWindowProfile(core, sizeof(core) / sizeof(*core)) == DeckGLCore);
    assert(DeckGLWindowValue(DeckGLCore, 99) == DeckGLCore);
    assert(DeckGLWindowValue(DeckGLCore, 5) == 1 && DeckGLWindowValue(DeckGLCore, 56) == 0);
    assert(DeckGLWindowValue(DeckGLCore, 12) == 24 && DeckGLWindowValue(DeckGLCore, 13) == 8);
    assert(DeckGLWindowProfile(legacy, sizeof(legacy) / sizeof(*legacy)) == DeckGLLegacy);
    assert(DeckGLWindowProfile(defaults, sizeof(defaults) / sizeof(*defaults)) == DeckGLLegacy);
    for (size_t i = 0; i < sizeof(invalid) / sizeof(*invalid); i++) assert(!DeckGLWindowProfile(invalid[i], 6));
}
int main(void) {
    testFormats();
    assert(!DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0x88B8));
    available = 1024;
    assert(!DeckMapBufferRange(NULL, mapBuffer, 0x8892, 0x88BA));
    assert(!DeckMapBufferRange(sizeOfBuffer, NULL, 0x8892, 0x88BA));
    assert(!DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0));
    for (uint32_t i = 0; i < 3; i++) {
        assert(DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0x88B8 + i) == &seen);
        assert(seen == i + 1);
    }
    puts("PASS: Cocoa window formats, desktop GL whole-buffer access, ES length and unbound buffer");
}
