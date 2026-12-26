// SPDX-License-Identifier: GPL-3.0-only
#include <stdio.h>
#include <assert.h>
#include "DeckGLBuffer.h"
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
int main(void) {
    assert(!DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0x88B8));
    available = 1024;
    assert(!DeckMapBufferRange(NULL, mapBuffer, 0x8892, 0x88BA));
    assert(!DeckMapBufferRange(sizeOfBuffer, NULL, 0x8892, 0x88BA));
    assert(!DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0));
    for (uint32_t i = 0; i < 3; i++) {
        assert(DeckMapBufferRange(sizeOfBuffer, mapBuffer, 0x8892, 0x88B8 + i) == &seen);
        assert(seen == i + 1);
    }
    puts("PASS: desktop GL whole-buffer access, ES length and unbound buffer");
}
