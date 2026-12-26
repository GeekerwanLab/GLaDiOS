// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#include <stdint.h>
#include <string.h>

// Unity's libmono-native imports these functions directly. Its System.Native
// calls are made by the mobile interpreter, so thread interrupt state, errors
// and internal calls must all belong to the same Mono runtime. Flat imports
// have no positive ordinal. Check the actual provider after gl_lookup.
extern void *DeckMonoImport(const char *path, const char *name, void *original);

static uint64_t DeckMonoDirectImport(const GuestBinder *binder, const char *symbol,
                                     const char *provider, uint64_t address) {
    if (!address || !symbol || strncmp(symbol, "_mono_", 6) || !provider ||
        !binder || !binder->set || !binder->image || !binder->path ||
        binder->image == binder->set->executable_image) return address;

    const char *name = symbol + 1;
    if (strcmp(name, "mono_thread_info_install_interrupt") &&
        strcmp(name, "mono_thread_info_uninstall_interrupt") &&
        strcmp(name, "mono_marshal_set_last_error") &&
        strcmp(name, "mono_add_internal_call_with_flags") &&
        strcmp(name, "mono_assertion_message")) return address;

    const GuestLibrary *owner = gl_library_at(binder->set, address);
    if (!owner || !owner->path || !owner->install_name || strcmp(owner->install_name, provider))
        return address;

    // Require the expected pair of sibling libraries. DeckMonoImport also
    // checks the full path against the framework selected for this session.
    static const char source[] = "/Contents/Frameworks/libmono-native.dylib";
    static const char runtime[] = "/Contents/Frameworks/libmonobdwgc-2.0.dylib";
    size_t length = strlen(binder->path);
    if (length < sizeof source) return address;
    size_t prefix = length - (sizeof source - 1);
    if (strcmp(binder->path + prefix, source) ||
        strncmp(binder->path, owner->path, prefix) ||
        strcmp(owner->path + prefix, runtime)) return address;
    return (uintptr_t)DeckMonoImport(owner->path, name, (void *)(uintptr_t)address);
}
