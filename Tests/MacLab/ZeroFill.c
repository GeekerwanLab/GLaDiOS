// SPDX-License-Identifier: GPL-3.0-only
#include <assert.h>
#include <stdio.h>
#include "DeckZeroFill.h"

int main(void) {
    unsigned char data[GM_PAGE_SIZE * 3];
    memset(data, 0xa5, sizeof data);
    NativeCodeMemory arena = {.writable = data, .size = sizeof data, .published = true};
    GMPage page = {.prot = GM_READ | GM_WRITE};
    size_t cleared = 0;
    assert(!DeckZeroFill(&page, &arena, SIZE_MAX, &cleared));
    assert(!DeckZeroFill(&page, &arena, 2 * GM_PAGE_SIZE + 1, &cleared));
    assert(DeckZeroFill(&page, &arena, GM_PAGE_SIZE, &cleared));
    assert(DeckZeroFill(&page, &arena, GM_PAGE_SIZE, &cleared));
    assert(cleared == 1);
    page.bytes = data;
    assert(DeckZeroFill(&page, &arena, 0, &cleared));
    page.bytes = NULL;
    page.prot = GM_READ | GM_EXEC;
    assert(DeckZeroFill(&page, &arena, 2 * GM_PAGE_SIZE, &cleared));
    for (size_t i = 0; i < GM_PAGE_SIZE; i++) {
        assert(data[i] == 0xa5 && data[i + GM_PAGE_SIZE] == 0 && data[i + 2 * GM_PAGE_SIZE] == 0xa5);
    }
    page.prot = GM_WRITE;
    arena.quarantined = true;
    assert(!DeckZeroFill(&page, &arena, 0, &cleared));
    puts("PASS: demand-zero data pages only, preserved staged bytes, boundaries and guards");
}
