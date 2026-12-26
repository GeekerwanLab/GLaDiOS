// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include "GuestMemory.h"
#include "NativeCodeMemory.h"
#include <string.h>

// A fresh Mach-O mapping has demand-zero pages, but the session provides
// an already prepared arena. Initialize only otherwise unstaged data pages
// within the verified image. No page protections or code bytes change.
static bool DeckZeroFill(const GMPage *page, NativeCodeMemory *arena, size_t offset, size_t *cleared) {
    if (page->bytes || !page->prot || (page->prot & GM_EXEC)) return true;
    if (!arena->published || !arena->writable || arena->quarantined ||
        offset > arena->size || GM_PAGE_SIZE > arena->size - offset) return false;
    static const unsigned char zeros[GM_PAGE_SIZE];
    unsigned char *data = (unsigned char *)arena->writable + offset;
    if (memcmp(data, zeros, sizeof zeros)) {
        memset(data, 0, sizeof zeros);
        ++*cleared;
    }
    return true;
}
