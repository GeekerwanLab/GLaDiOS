// SPDX-License-Identifier: GPL-3.0-only
#include "GuestImage.h"
#include <assert.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <string.h>

// A synthetic, non-executable fixture. Only the final read-only LINKEDIT
// can be short. Rounding its virtual length must leave file bounds intact.
typedef struct {
    struct mach_header_64 header;
    struct segment_command_64 text, link;
} Commands;

static bool accepts(const Commands *c, bool library) {
    const char *name = "test-bundle.image";
    FILE *file = fopen(name, "wb");
    assert(file && fwrite(c, sizeof(*c), 1, file) == 1);
    assert(!fseek(file, GM_PAGE_SIZE + 96, SEEK_SET) && fputc(7, file) == 7);
    assert(!fclose(file));
    GuestImage image = {0};
    char error[256];
    bool loaded = (library ? gi_load_library : gi_load)(name, &image, error, sizeof error);
    if (loaded) {
        assert(image.file_type == c->header.filetype && image.segment_count == 2);
        assert(image.segments[1].size == GM_PAGE_SIZE && image.segments[1].file_size == 97);
    }
    gi_destroy(&image);
    assert(remove(name) == 0);
    return loaded;
}

int main(void) {
    Commands base = {
        .header = {.magic = MH_MAGIC_64, .cputype = CPU_TYPE_ARM64, .cpusubtype = CPU_SUBTYPE_ARM64_ALL,
                   .filetype = MH_BUNDLE, .ncmds = 2, .sizeofcmds = 2 * sizeof(struct segment_command_64)},
        .text = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(struct segment_command_64), .segname = "__TEXT",
                 .vmaddr = 0x100000000, .vmsize = GM_PAGE_SIZE, .filesize = GM_PAGE_SIZE,
                 .maxprot = 5, .initprot = 5},
        .link = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(struct segment_command_64), .segname = "__LINKEDIT",
                 .vmaddr = 0x100000000 + GM_PAGE_SIZE, .vmsize = 97, .fileoff = GM_PAGE_SIZE, .filesize = 97,
                 .maxprot = 1, .initprot = 1}
    };
    assert(accepts(&base, true) && !accepts(&base, false));
    Commands changed = base;
    changed.header.filetype = MH_DYLIB;
    assert(accepts(&changed, true));
    changed.header.filetype = MH_EXECUTE;
    assert(!accepts(&changed, true));
    changed = base; changed.link.maxprot = 3;
    assert(!accepts(&changed, true));
    changed = base; changed.link.filesize--;
    assert(!accepts(&changed, true));
    changed = base; changed.link.vmsize--;
    assert(!accepts(&changed, true));
    changed = base; changed.link.vmaddr = base.text.vmaddr;
    assert(!accepts(&changed, true));
    changed = base; strcpy(changed.link.segname, "__DATA");
    assert(!accepts(&changed, true));
    puts("PASS: Mach-O bundles as libraries only, bounded terminal LINKEDIT");
}
