// SPDX-License-Identifier: GPL-3.0-only
// Use the mobile host for complete supported managed exports. Otherwise
// forward to the original runtime. A retry can succeed after a failure.
extern void DeckMacRuntimeIssue(int32_t kind, int32_t code);
#if IDECK_RELEASE
static void *DeckServiceSymbol(const GuestLinkSet *, const char *, void *);
#include "DeckManagedNative.inc"
#include "DeckMonoNative.inc"
#endif
typedef int32_t (*DeckCoreInit)(const char *, const char *, int32_t,
                                const char **, const char **, void **, uint32_t *);
static DeckCoreInit deckCoreInit;

static int32_t DeckStartCore(const char *exe, const char *domain, int32_t count,
                             const char **keys, const char **values, void **handle, uint32_t *identifier) {
    int32_t result = deckCoreInit(exe, domain, count, keys, values, handle, identifier);
    int saved = errno;
    if (result < 0) DeckMacRuntimeIssue(1, result);
    else if (handle && *handle) DeckMacRuntimeIssue(9, 3);
    errno = saved;
    return result;
}

static void *DeckManagedEntry(const char *name, void *value) {
    if (!name || !value) return value;
#if IDECK_RELEASE
    if (!strncmp(name, "Steam", 5)) return DeckServiceSymbol(&carried, name, value);
#endif
    bool mono = !strncmp(name,"mono_",5) || !strncmp(name,"monoeg_",7) || !strncmp(name,"GC_",3);
    if (!mono && strncmp(name, "coreclr_", 8)) return value;
    const GuestLibrary *lib = gl_library_at(&carried, (uintptr_t)value);
    const char *leaf = lib && lib->path ? strrchr(lib->path, '/') : NULL;
#if IDECK_RELEASE
    if (mono && leaf && !strcmp(leaf + 1, "libmonobdwgc-2.0.dylib")) {
        extern void *DeckMonoImport(const char *, const char *, void *);
        return DeckMonoImport(lib->path, name, value);
    }
#endif
    if (!leaf || strcmp(leaf + 1, "libcoreclr.dylib")) return value;
#if IDECK_RELEASE
    extern void *DeckCLRImport(const char *, const char *);
    void *mobile = DeckCLRImport(lib->path, name);
    if (mobile) return mobile;
#endif
    if (strcmp(name, "coreclr_initialize")) return value;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ deckCoreInit = (DeckCoreInit)value; });
    return deckCoreInit == (DeckCoreInit)value ? (void *)DeckStartCore : value;
}
