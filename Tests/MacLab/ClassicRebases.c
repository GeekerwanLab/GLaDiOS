// Synthetic Mach-O dyld bytecode. No guest library or executable needed.
#include "GuestFixups.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static bool noImports(const char *symbol, int ordinal, bool weak, bool lazy, uint64_t *value, void *context) {
    (void)symbol;
    (void)ordinal;
    (void)weak;
    (void)lazy;
    (void)value;
    (void)context;
    assert(0 && "This fixture must never bind imports");
    return false;
}

static void check(const uint8_t *bytes, size_t length, bool expected, size_t rebases) {
    const uint64_t base = 0x100000000;
    GuestImage image = {0};
    image.mapped_size = GM_PAGE_SIZE;
    image.segment_count = 1;
    image.segments[0] =
        (GISegment){.address = base, .size = GM_PAGE_SIZE, .file_size = GM_PAGE_SIZE, .prot = 3};
    image.rebase_offset = 512;
    image.rebase_size = (uint32_t)length;
    assert(gm_map(&image.memory, base, GM_PAGE_SIZE, 3, 7, false, false) == GM_OK);
    assert(gm_populate(&image.memory, base + 512, bytes, length) == GM_OK);
    GFStats stats;
    char error[256];
    bool ok = gf_apply(&image, 16384, noImports, NULL, &stats, error, sizeof(error));
    assert(ok == expected);
    if (ok) {
        assert(stats.rebases == rebases && stats.binds == 0);
        for (size_t i = 0; i < rebases; ++i) {
            uint64_t slot = 0;
            assert(gm_read(&image.memory, base + i * 8, &slot, 8) == GM_OK);
            assert(slot == 16384);
        }
    }
    gi_destroy(&image);
}

static bool resolve(const char *symbol, int ordinal, bool weak, bool lazy, uint64_t *value, void *context) {
    (void)context;
    assert(!strcmp(symbol, "_x") && ordinal == 1 && !weak);
    *value = lazy ? 11 : 42;
    return true;
}

static void bindStream(const uint8_t *bytes, size_t length, bool lazy, bool expected) {
    const uint64_t base = 0x100000000;
    GuestImage image = {0};
    image.mapped_size = GM_PAGE_SIZE;
    image.segment_count = image.dylib_count = 1;
    image.segments[0] =
        (GISegment){.address = base, .size = GM_PAGE_SIZE, .file_size = GM_PAGE_SIZE, .prot = 3};
    if (lazy) {
        image.lazy_bind_offset = 512;
        image.lazy_bind_size = (uint32_t)length;
    } else {
        image.bind_offset = 512;
        image.bind_size = (uint32_t)length;
    }
    assert(gm_map(&image.memory, base, GM_PAGE_SIZE, 3, 7, false, false) == GM_OK);
    assert(gm_populate(&image.memory, base + 512, bytes, length) == GM_OK);
    GFStats stats;
    char error[256];
    assert(gf_apply(&image, 0, resolve, NULL, &stats, error, sizeof error) == expected);
    if (expected) {
        uint64_t slot = 0;
        assert(stats.binds == 1 && stats.rebases == 0);
        assert(gm_read(&image.memory, base, &slot, 8) == GM_OK);
        assert(slot == (lazy ? 11 : 42));
    }
    gi_destroy(&image);
}

int main(void) {
    // Set type, set segment/offset, then five consecutive pointer actions.
    const uint8_t exact[] = {0x11, 0x20, 0, 0x51, 0x51, 0x51, 0x51, 0x53};
    check(exact, sizeof exact, true, 7);
    check(exact, sizeof exact - 1, false, 0); // no DONE and no alignment
    uint8_t variant[8];
    memcpy(variant, exact, sizeof exact);
    variant[7] = 0;
    check(variant, sizeof variant, true, 4);
    variant[7] = 0x60; // incomplete ULEB
    check(variant, sizeof variant, false, 0);
    variant[7] = 0x40; // complete increment but no terminal action
    check(variant, sizeof variant, false, 0);
    variant[7] = 0x50; // zero repetitions
    check(variant, sizeof variant, false, 0);
    variant[7] = 0xff;
    check(variant, sizeof variant, false, 0);

    // Ordinal 1, symbol _x, segment 0 at offset 0, DO_BIND, optional DONE.
    uint8_t bind[] = {0x11, 0x40, '_', 'x', 0, 0x70, 0, 0x90, 0};
    bindStream(bind, 8, false, true);
    bindStream(bind, 9, false, true);
    bindStream(bind, 8, true, false);
    bindStream(bind, 9, true, true);
    bindStream(bind, 7, false, false);
    bind[7] = 0xa0; // DO_BIND_ADD_ADDR_ULEB, missing argument.
    bindStream(bind, 8, false, false);
    bind[7] = 0x11; // Last byte selects a library but performs no action.
    bindStream(bind, 8, false, false);
    bind[7] = 0x90;
    bind[5] = 0x71; // Nonexistent segment.
    bindStream(bind, 8, false, false);
    puts("PASS: exact-end classic rebase and bind streams and malformed terminal records");
}
