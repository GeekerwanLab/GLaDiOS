// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Only direct ARM64 code exports of the verified main program are eligible.
// Plugin exports and the host's other Mono implementations are unrelated.
static void *DeckGodotMainSymbol(const char *name) {
    GIExport entry;
    if (gi_export(&guest.image, name, &entry, NULL, 0) != GI_EXPORT_FOUND ||
        entry.per_thread || entry.absolute || (entry.address & 3)) return NULL;
    for (size_t i = 0; i < guest.image.segment_count; ++i) {
        const GISegment *s = &guest.image.segments[i];
        if (!(s->prot & PROT_EXEC) || (s->prot & PROT_WRITE) || entry.address < s->address ||
            s->file_size < 4 || entry.address - s->address > s->file_size - 4) continue;
        void *address = (void *)(uintptr_t)(entry.address + guest.slide);
        return arena_contains(&guest.arena, address, 4) ? address : NULL;
    }
    return NULL;
}

static void DeckPrepareGodotMono(void) {
    if (![native_profile_identifier isEqualToString:@"steam-macos"] ||
        ![NSClassFromString(@"GodotApplication") isSubclassOfClass:NSClassFromString(@"NSApplication")] ||
        ![NSClassFromString(@"GodotContentView") isSubclassOfClass:NSClassFromString(@"NSOpenGLView")]) return;
    DeckStartGodotMono(DeckGodotMainSymbol);
}
