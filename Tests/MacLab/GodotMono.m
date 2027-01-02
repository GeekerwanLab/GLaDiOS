// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Synthetic embedding API. No game, executable mapping, or Mono runtime.
#import <Foundation/Foundation.h>
#include <assert.h>
#include "GuestImage.h"
#include "DeckGodotMono.inc"

static int module, profiler, imageToken, assemblyToken;
void *mono_aot_module_mscorlib_info = &module;
const unsigned char DeckGodotCorlib[] = {42};
const uint32_t DeckGodotCorlibSize = sizeof DeckGodotCorlib;
static DeckMonoPreload loader;
static void *loaderData;
static DeckMonoDomainLoading loading;
static unsigned registrations, installed, closed, modes;
static bool matching, available;

static char *version(void) { return strdup(matching ? "6.12.0 (explicit/0cbf0e29)" : "6.12.0 (other)"); }
static void *create(void *p) { assert(!p); return &profiler; }
static void onLoading(void *p, DeckMonoDomainLoading fn) { assert(p == &profiler); loading = fn; }
static void registerCore(void *p) { assert(p == &module && loading); registrations++; }
static void setMode(int mode) { assert(mode == 5 && registrations == 1); modes++; }
static void install(DeckMonoPreload fn, void *p) { loader = fn; loaderData = p; installed++; }
static const char *getName(void *p) { return p; }
static void *openImage(char *bytes, uint32_t length, int copy, int *status, int refOnly, const char *name) {
    assert(bytes == (char *)DeckGodotCorlib && length == 1 && copy && !*status && !refOnly);
    assert(!strcmp(name, "mscorlib.dll"));
    return &imageToken;
}
static void *loadImage(void *p, const char *name, int *status, int refOnly) {
    assert(p == &imageToken && !strcmp(name, "mscorlib.dll") && !*status && !refOnly);
    return &assemblyToken;
}
static void closeImage(void *p) { assert(p == &imageToken); closed++; }
static void *lookup(const char *name) {
    if (!strcmp(name, "_mono_get_runtime_build_info")) return version;
    if (!strcmp(name, "_mono_free")) return free;
    if (!strcmp(name, "_mono_jit_set_aot_mode")) return setMode;
    if (!strcmp(name, "_mono_aot_register_module")) return registerCore;
    if (!strcmp(name, "_mono_profiler_create")) return create;
    if (!strcmp(name, "_mono_profiler_set_domain_loading_callback")) return onLoading;
    if (!strcmp(name, "_mono_install_assembly_preload_hook")) return install;
    if (!strcmp(name, "_mono_assembly_name_get_name")) return getName;
    if (!strcmp(name, "_mono_image_open_from_data_with_name")) return openImage;
    if (!strcmp(name, "_mono_assembly_load_from_full")) return loadImage;
    if (!strcmp(name, "_mono_image_close")) return closeImage;
    if (!strcmp(name, "_mono_ee_interp_init") && available) return &module;
    return NULL;
}

static struct { GuestImage image; uint64_t slide; int arena; } guest;
static GIExport candidate;
static GIExportResult result;
static NSString *native_profile_identifier;
static unsigned queries;
GIExportResult gi_export(const GuestImage *image, const char *symbol, GIExport *out, char *error, size_t len) {
    assert(image == &guest.image && symbol && !error && !len);
    *out = candidate;
    queries++;
    return result;
}
static bool arena_contains(int *arena, void *addr, size_t length) {
    assert(arena == &guest.arena && length == 4);
    return (uintptr_t)addr >= 0x2000 && (uintptr_t)addr <= 0x200c;
}
#include "DeckGodotExports.inc"

static void testExports(void) {
    native_profile_identifier = @"steam-macos";
    DeckPrepareGodotMono();
    assert(!queries); // No Godot classes.
    guest.slide = 0x1000;
    guest.image.segment_count = 1;
    GISegment *code = &guest.image.segments[0];
    code->prot = PROT_EXEC | PROT_READ;
    code->address = 0x1000;
    code->file_size = 16;
    candidate.address = 0x100c;
    result = GI_EXPORT_FOUND;
    assert((uintptr_t)DeckGodotMainSymbol("_func") == 0x200c);
    result = GI_EXPORT_REEXPORT;
    assert(!DeckGodotMainSymbol("_func"));
    result = GI_EXPORT_FOUND;
    candidate.per_thread = true;
    assert(!DeckGodotMainSymbol("_func"));
    candidate.per_thread = false;
    candidate.absolute = true;
    assert(!DeckGodotMainSymbol("_func"));
    candidate.absolute = false;
    code->prot |= PROT_WRITE;
    assert(!DeckGodotMainSymbol("_func"));
    code->prot = PROT_READ;
    assert(!DeckGodotMainSymbol("_func"));
    code->prot |= PROT_EXEC;
    candidate.address = 0x1001;
    assert(!DeckGodotMainSymbol("_func"));
    candidate.address = 0x1010;
    assert(!DeckGodotMainSymbol("_func"));
    code->file_size = 32;
    assert(!DeckGodotMainSymbol("_func")); // Beyond arena.
}

int main(void) {
    @autoreleasepool {
        testExports();
        int anon = MAP_PRIVATE | MAP_ANON, flags = anon | MAP_JIT;
        int rw = PROT_READ | PROT_WRITE;
        assert(!DeckStartGodotMono(NULL));
        assert(!DeckStartGodotMono(lookup));
        available = true;
        assert(!DeckStartGodotMono(lookup));
        assert(!modes && !registrations && !loading);
        assert(DeckGodotMapFlags(rw, flags, -1, 0) == flags);
        matching = true;
        assert(DeckStartGodotMono(lookup));
        assert(!DeckStartGodotMono(lookup));
        assert(modes == 1 && registrations == 1 && !installed);
        loading(NULL, NULL);
        loading(NULL, NULL);
        assert(installed == 1 && loader);
        assert(!loader("Game", NULL, loaderData) && !loader("other/mscorlib.dll", NULL, loaderData));
        assert(!closed && loader("mscorlib", NULL, loaderData) == &assemblyToken && closed == 1);
        assert(DeckGodotMapFlags(rw, flags, -1, 0) == anon);
        assert(DeckGodotMapFlags(PROT_NONE, flags, -1, 0) == anon);
        assert(DeckGodotMapFlags(PROT_EXEC | rw, flags, -1, 0) == flags);
        assert(DeckGodotMapFlags(rw, flags, 3, 0) == flags);
        assert(DeckGodotMapFlags(rw, flags, -1, 4096) == flags);
        assert(DeckGodotMapFlags(rw, flags | MAP_FIXED, -1, 0) == (flags | MAP_FIXED));
        puts("PASS: Godot code exports, exact Mono revision, preload scope and non-executable data");
    }
}
