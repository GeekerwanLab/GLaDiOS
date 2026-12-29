// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Some Mac launchers keep compressed debug sections in the file without
// reserving any VM range. The section addresses are debugger coordinates.
// Validate the records as file data only. Do not decompress or map them.
static bool DeckDebugRecords(FILE *stream, uint64_t slice, uint64_t sliceSize, uint64_t cursor,
                             uint64_t commandsEnd, const struct segment_command_64 *s) {
    static const char name[16] = "__DWARF";
    if (memcmp(s->segname, name, sizeof name) || s->vmaddr || s->vmsize || s->initprot ||
        (s->maxprot != 0 && s->maxprot != 7) || s->flags || !s->filesize ||
        s->fileoff < commandsEnd || !within(s->fileoff, s->filesize, sliceSize) ||
        !s->nsects || s->cmdsize != sizeof *s + (uint64_t)s->nsects * sizeof(struct section_64)) return false;

    uint64_t next = s->fileoff, end = next + s->filesize;
    uint32_t attributes = 0;
    for (uint32_t i = 0; i < s->nsects; ++i) {
        struct section_64 section;
        if (!read_at(stream, slice + cursor + sizeof *s + i * sizeof section, &section, sizeof section) ||
            memcmp(section.segname, name, sizeof name) ||
            (section.flags & ~S_ATTR_DEBUG) || (i && section.flags != attributes) ||
            section.align > 31 || section.reloff || section.nreloc ||
            section.reserved1 || section.reserved2 || section.reserved3 ||
            section.offset != next || !section.size || !within(next, section.size, end) ||
            section.addr > UINT64_MAX - section.size) return false;
        const char *key = section.sectname;
        if (strncmp(key, "__debug_", 8) && strncmp(key, "__zdebug_", 9) &&
            strncmp(key, "__apple_", 8) && strncmp(key, "__zapple_", 9)) return false;
        attributes = section.flags;
        next += section.size;
    }
    return next == end;
}

static bool DeckSeparateDebugData(const GuestImage *image, const struct segment_command_64 *debug) {
    if (!debug->filesize) return true;
    for (size_t i = 0; i < image->segment_count; ++i) {
        const GISegment *mapped = &image->segments[i];
        // Each file range was checked against the same slice first.
        if (mapped->file_size && mapped->file_offset < debug->fileoff + debug->filesize &&
            debug->fileoff < mapped->file_offset + mapped->file_size) return false;
    }
    return true;
}
