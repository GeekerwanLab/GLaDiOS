// Classic Mach-O pointer fields in arrays of packed data, in private buffers.
#include "GuestFixups.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static bool noImports(const char *symbol, int ordinal, bool weak, bool lazy, uint64_t *value, void *context) {
    (void)symbol; (void)ordinal; (void)weak; (void)lazy; (void)value; (void)context;
    assert(0 && "an unaligned bind must be rejected before symbol lookup");
    return false;
}

static void check(const char *name, unsigned prot, size_t bytes, unsigned offset, bool bind, bool valid) {
    const uint64_t base = 1ULL << 32;
    GuestImage image = {0};
    image.mapped_size = 2 * GM_PAGE_SIZE;
    image.segment_count = 1;
    GISegment *s = &image.segments[0];
    s->address = base;
    s->size = image.mapped_size;
    s->file_size = bytes;
    s->prot = prot;
    strcpy(s->name, name);
    assert(gm_map(&image.memory, base, image.mapped_size, 3, 7, false, false) == GM_OK);
    uint8_t data[100], expected[100];
    memset(data, 0x5a, sizeof(data));
    memcpy(expected, data, sizeof(data));
    assert(gm_populate(&image.memory, base + offset - 1, data, sizeof(data)) == GM_OK);
    const uint8_t rebase[] = {0x11, 0x20, (uint8_t)(0x80 | (offset & 127)), (uint8_t)(offset >> 7),
                              0x80, 3, 36, 0};
    const uint8_t binding[] = {0x40, '_', 'x', 0, 0x51, 0x70, 4, 0x90, 0};
    if (bind) {
        image.bind_offset = 512;
        image.bind_size = sizeof(binding);
        assert(gm_populate(&image.memory, base + 512, binding, sizeof(binding)) == GM_OK);
    } else {
        image.rebase_offset = 512;
        image.rebase_size = sizeof(rebase);
        assert(gm_populate(&image.memory, base + 512, rebase, sizeof(rebase)) == GM_OK);
    }
    GFStats stats;
    char error[256];
    assert(gf_apply(&image, 16384, noImports, NULL, &stats, error, sizeof(error)) == valid);
    if (valid) {
        assert(stats.rebases == 3 && stats.binds == 0);
        uint64_t value = 0x5a5a5a5a5a5a5a5aULL + 16384;
        for (unsigned i = 0; i < 3; ++i) memcpy(expected + 1 + 44 * i, &value, sizeof(value));
    }
    assert(gm_read(&image.memory, base + offset - 1, data, sizeof(data)) == GM_OK);
    assert(memcmp(data, expected, sizeof(data)) == 0);
    gi_destroy(&image);
}

int main(void) {
    check("__DATA", 3, 2 * GM_PAGE_SIZE, 4, false, true);
    check("__DATA", 3, 2 * GM_PAGE_SIZE, GM_PAGE_SIZE - 4, false, true);
    check("__DATA", 3, 2 * GM_PAGE_SIZE, 2, false, false);
    check("__DATA", 3, GM_PAGE_SIZE, GM_PAGE_SIZE - 4, false, false);
    check("__DATA", 3, 2 * GM_PAGE_SIZE, 4, true, false);
    check("__DATA", 7, 2 * GM_PAGE_SIZE, 4, false, false);
    check("__TEXT", 3, 2 * GM_PAGE_SIZE, 4, false, false);
    puts("PASS: 44-byte records, packed cross-page pointers, bounds, alignment and segment restrictions");
}
