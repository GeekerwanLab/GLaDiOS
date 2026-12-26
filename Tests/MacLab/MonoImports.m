// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include "GuestLink.h"
typedef struct {
    const GuestLinkSet *set;
    const GuestImage *image;
    const char *path;
} GuestBinder;
static GuestLinkSet images;
static GuestImage entry, helper;
static int calls;
static void desktop(void) {}
static void mobile(void) {}
static const char *match;
static const char *runtime = "/root/Demo.app/Contents/Frameworks/libmonobdwgc-2.0.dylib";
static bool available = true;
static bool selected = true;

const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t address) {
    assert(set == &images);
    return address == (uintptr_t)desktop ? &set->libraries[0] : NULL;
}
void *DeckMonoImport(const char *path, const char *name, void *original) {
    assert(!strcmp(path, runtime));
    assert(!strcmp(name, match));
    assert(original == (void *)desktop);
    calls++;
    if (!selected) return original;
    return available ? (void *)mobile : NULL;
}
#include "DeckMonoImports.inc"

int main(void) {
    const char *provider = "@rpath/libmonobdwgc-2.0.dylib";
    const char *consumer = "/root/Demo.app/Contents/Frameworks/libmono-native.dylib";
    images.executable_image = &entry;
    images.libraries[0].path = (char *)runtime;
    images.libraries[0].install_name = (char *)provider;
    images.count = 1;
    GuestBinder b = { &images, &helper, consumer };
    uint64_t code = (uintptr_t)desktop;
    const char *imports[] = {
        "_mono_thread_info_install_interrupt", "_mono_thread_info_uninstall_interrupt",
        "_mono_marshal_set_last_error", "_mono_add_internal_call_with_flags", "_mono_assertion_message",
    };
    for (size_t i = 0; i < sizeof(imports) / sizeof(*imports); ++i) {
        match = imports[i] + 1;
        assert(DeckMonoDirectImport(&b, imports[i], provider, code) == (uintptr_t)mobile);
    }
    assert(calls == 5);
    const char *symbol = imports[0];
    match = symbol + 1;
    selected = false;
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    selected = true; available = false;
    assert(!DeckMonoDirectImport(&b, symbol, provider, code));
    available = true;
    assert(!DeckMonoDirectImport(&b, symbol, provider, 0));
    assert(DeckMonoDirectImport(&b, symbol, provider, 99) == 99);
    assert(DeckMonoDirectImport(&b, symbol, "other", code) == code);
    assert(DeckMonoDirectImport(&b, "_mono_jit_init_version", provider, code) == code);
    assert(DeckMonoDirectImport(&b, "_mono_thread_info_install_interrupt2", provider, code) == code);
    assert(DeckMonoDirectImport(&b, NULL, provider, code) == code);
    assert(DeckMonoDirectImport(NULL, symbol, provider, code) == code);
    b.image = &entry;
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    b.image = &helper;
    b.path = "/root/Demo.app/Contents/PlugIns/libmono-native.dylib";
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    b.path = "/root/Alt.app/Contents/Frameworks/libmono-native.dylib";
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    b.path = consumer;
    images.libraries[0].path = "x";
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    images.libraries[0].path = "/root/Demo.app/Contents/Frameworks/libmonobdwgc-2.0.dylib.bak";
    assert(DeckMonoDirectImport(&b, symbol, provider, code) == code);
    assert(calls == 7);
    puts("PASS: Unity Mono helper, matching owner, exact imports and unavailable callbacks");
}
