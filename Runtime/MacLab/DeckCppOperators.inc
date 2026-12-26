// SPDX-License-Identifier: GPL-3.0-only
#include <dlfcn.h>
#include <mach-o/loader.h>
#include <string.h>

// On macOS a replacement global operator is coalesced across the process,
// including libc++. A guest UnityPlayer is not part of iOS dyld's namespace.
// Its allocation header cannot be passed to the host's std::string growth
// and destruction routines. Keep a secondary library's ordinary libc++
// allocation pair together with the system library it linked. Leave
// UnityPlayer's own definitions and explicit two-level imports alone.
static bool DeckReplaceableOperator(const char *symbol) {
    if (!symbol || strncmp(symbol, "__Z", 3)) return false;
    const char *name = symbol + 3;
    bool alloc = !strncmp(name, "nwm", 3) || !strncmp(name, "nam", 3);
    bool release = !strncmp(name, "dlPv", 4) || !strncmp(name, "daPv", 4);
    if (!alloc && !release) return false;
    const char *suffix = name + (alloc ? 3 : 4);
    if (release && *suffix == 'm') ++suffix;
    if (!strncmp(suffix, "St11align_val_t", sizeof("St11align_val_t") - 1))
        suffix += sizeof("St11align_val_t") - 1;
    return !*suffix || !strcmp(suffix, "RKSt9nothrow_t");
}

static void *DeckLinkedOperator(const GuestBinder *binder, int ordinal, const char *provider, const char *symbol) {
    if (ordinal != BIND_SPECIAL_DYLIB_WEAK_LOOKUP || !provider || !binder || !binder->set || !binder->host ||
        !binder->image || binder->image == binder->set->executable_image ||
        !binder->path || !DeckReplaceableOperator(symbol)) return NULL;
    const char *leaf = strrchr(provider, '/');
    if (strcmp(leaf ? leaf + 1 : provider, "UnityPlayer.dylib")) return NULL;
    const char *consumer = strrchr(binder->path, '/');
    if (!consumer || !strcmp(consumer + 1, "UnityPlayer.dylib")) return NULL;
    for (size_t i = 0; i < binder->image->dylib_count; ++i) {
        const char *name = binder->image->dylibs[i];
        if (!name || (strcmp(name, "/usr/lib/libc++.1.dylib") && strcmp(name, "/usr/lib/libc++.dylib"))) continue;
        void *handle = binder->host[i];
        return handle && handle != ABSENT_LIBRARY ? dlsym(handle, symbol + 1) : NULL;
    }
    return NULL;
}

// GuestLink coalesces replaceable definitions across images only when
// MH_WEAK_DEFINES is set. Some launchers export strong new/delete thunks
// without advertising coalescing. Their plug-ins keep the system allocator.
// Do not route the host's libc++ allocations through the private thunks:
// a plug-in can release those strings with its own system operator delete.
static bool DeckSharesMainOperators(const GuestImage *main) {
    return main && main->weak_defines;
}
