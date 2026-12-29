// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#include "GuestImage.h"
#include <assert.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <string.h>

typedef struct {
    struct mach_header_64 header;
    struct segment_command_64 text, debug;
    struct section_64 sections[2];
    struct segment_command_64 link;
    struct entry_point_command entry;
} Fixture;

static bool accepts(const Fixture *layout) {
    const char *name = "debug-layout.image";
    FILE *f = fopen(name, "wb");
    assert(f && fwrite(layout, sizeof *layout, 1, f) == 1);
    assert(fseek(f, 2 * GM_PAGE_SIZE + 95, SEEK_SET) == 0 && fputc(7, f) == 7);
    assert(!fclose(f));
    GuestImage image = {0};
    char error[256];
    bool loaded = gi_load(name, &image, error, sizeof error);
    if (loaded) {
        assert(image.segment_count == 3 && image.entry == layout->text.vmaddr + 4096);
        GISegment *debug = &image.segments[1];
        assert(!strcmp(debug->name, "__DWARF") && !debug->size && !debug->file_size);
        assert(!debug->prot && !debug->maxprot);
        assert(!strcmp(image.segments[2].name, "__LINKEDIT"));
        assert(image.mapped_size == 2 * GM_PAGE_SIZE && image.file_backed_size == GM_PAGE_SIZE + 96);
        Fixture actual;
        assert(gm_read(&image.memory, image.header_address, &actual, sizeof actual) == GM_OK);
        assert(!memcmp(layout, &actual, sizeof actual));
    }
    gi_destroy(&image);
    assert(!remove(name));
    return loaded;
}

int main(void) {
    Fixture sample = {
        .header = {.magic = MH_MAGIC_64, .cputype = CPU_TYPE_ARM64, .cpusubtype = CPU_SUBTYPE_ARM64_ALL,
                   .filetype = MH_EXECUTE, .ncmds = 4,
                   .sizeofcmds = sizeof(Fixture) - sizeof(struct mach_header_64)},
        .text = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(struct segment_command_64), .segname = "__TEXT",
                 .vmaddr = 0x100000000, .vmsize = GM_PAGE_SIZE, .filesize = GM_PAGE_SIZE,
                 .maxprot = 5, .initprot = 5},
        .debug = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(struct segment_command_64) + 2 * sizeof(struct section_64),
                  .segname = "__DWARF", .maxprot = 7, .nsects = 2, .fileoff = GM_PAGE_SIZE, .filesize = 80},
        .sections = {
            {.sectname = "__zdebug_info", .segname = "__DWARF", .addr = 0x100044000,
             .offset = GM_PAGE_SIZE, .size = 68},
            {.sectname = "__apple_names", .segname = "__DWARF", .addr = 0x100044044,
             .offset = GM_PAGE_SIZE + 68, .size = 12},
        },
        .link = {.cmd = LC_SEGMENT_64, .cmdsize = sizeof(struct segment_command_64), .segname = "__LINKEDIT",
                 .vmaddr = 0x100000000 + GM_PAGE_SIZE, .vmsize = GM_PAGE_SIZE, .fileoff = 2 * GM_PAGE_SIZE,
                 .filesize = 96, .maxprot = 1, .initprot = 1},
        .entry = {.cmd = LC_MAIN, .cmdsize = sizeof(struct entry_point_command), .entryoff = 4096}
    };
    assert(accepts(&sample));
    Fixture other = sample;
    other.sections[0].flags = other.sections[1].flags = S_ATTR_DEBUG;
    other.debug.maxprot = 0;
    assert(accepts(&other));
#define REJECT(change) do { other = sample; other.change; assert(!accepts(&other)); } while (0)
    REJECT(debug.initprot = 1);
    REJECT(debug.segname[4] = 'X');
    REJECT(debug.vmaddr = 4096);
    REJECT(debug.filesize += 1);
    REJECT(debug.nsects = 1);
    REJECT(debug.fileoff = UINT64_MAX);
    REJECT(sections[0].segname[2] = 'A');
    REJECT(sections[0].sectname[2] = 'X');
    REJECT(sections[0].flags = S_ATTR_DEBUG);
    REJECT(sections[1].align = UINT32_MAX);
    REJECT(sections[0].flags = S_MOD_INIT_FUNC_POINTERS);
    REJECT(sections[0].flags = S_THREAD_LOCAL_VARIABLES);
    REJECT(sections[0].nreloc = 1);
    REJECT(sections[0].size = UINT64_MAX);
    REJECT(sections[1].offset--);
    REJECT(link.fileoff = GM_PAGE_SIZE + 16);
    REJECT(entry.entryoff = GM_PAGE_SIZE);
#undef REJECT
    puts("PASS: file-only debug records preserve segment ordinals, header bytes and unmapped ranges");
}
