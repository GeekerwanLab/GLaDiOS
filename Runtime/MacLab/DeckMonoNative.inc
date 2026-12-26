// SPDX-License-Identifier: GPL-3.0-only
// Bridge Mono's documented native-library fallback to the guest link set.
// A path from managed code is only a lookup key. No file is opened here.
// Unity's desktop config can name a framework with a .dll suffix even
// though the signed-in-package resolver has already placed its .dylib.
static NSString *DeckMonoLeaf(NSString *leaf) {
    if ([@[@"dll", @"dylib", @"bundle"] containsObject:leaf.pathExtension])
        leaf = leaf.stringByDeletingPathExtension;
    if ([leaf hasPrefix:@"lib"] && leaf.length > 3) leaf = [leaf substringFromIndex:3];
    return leaf;
}

static void *DeckMonoFindLibrary(const char *name) {
    if (!name || !*name || strnlen(name, PATH_MAX) >= PATH_MAX) return NULL;
    @autoreleasepool {
        NSString *query = [NSString stringWithUTF8String:name];
        if (!query || [query hasPrefix:@"."] || [query containsString:@"\\"] ||
            [query containsString:@":"] || [query.pathComponents containsObject:@".."]) return NULL;
        NSString *key = DeckMonoLeaf(query.lastPathComponent);
        if (!key.length || [key hasPrefix:@"."]) return NULL;
        NSString *directory = nil;
        if (![query isEqual:query.lastPathComponent]) {
            char resolved[PATH_MAX];
            if (!query.isAbsolutePath ||
                !realpath(query.stringByDeletingLastPathComponent.fileSystemRepresentation, resolved)) return NULL;
            directory = [NSString stringWithUTF8String:resolved];
            if (!directory) return NULL;
        }
        GuestLibrary *result = NULL;
        for (size_t i = 0; i < carried.count; i++) {
            GuestLibrary *library = &carried.libraries[i];
            if (!library->path) continue;
            NSString *file = [NSString stringWithUTF8String:library->path];
            if (![DeckMonoLeaf(file.lastPathComponent) isEqual:key]) continue;
            BOOL framework = [file hasSuffix:@"/Contents/Frameworks/libmono-native.dylib"] ||
                             [file hasSuffix:@"/Contents/Frameworks/libMonoPosixHelper.dylib"];
            if (!framework && ![file containsString:@"/Contents/PlugIns/"]) continue;
            if (directory) {
                char parent[PATH_MAX];
                if (!realpath(file.stringByDeletingLastPathComponent.fileSystemRepresentation, parent) ||
                    strcmp(parent, directory.fileSystemRepresentation)) continue;
            }
            if (result) return NULL;
            result = library;
        }
        return result;
    }
}

static void *DeckMonoFindExport(void *module, const char *symbol) {
    if (!module || !symbol || !*symbol || strnlen(symbol, 512) >= 512) return NULL;
    for (size_t i = 0; i < carried.count; i++) {
        if (module != &carried.libraries[i]) continue;
        void *value = placed_symbol(0, i + 1, symbol, true);
        if (value && gl_library_at(&carried, (uintptr_t)value) == module) return value;
        break;
    }
    return NULL;
}

typedef void *(*DeckMonoLoad)(const char *, int, char **, void *);
typedef void *(*DeckMonoSymbol)(void *, const char *, char **, void *);
typedef void *(*DeckMonoClose)(void *, void *);
static void *(*deckMonoAllocate)(size_t);

static void *DeckMonoOpen(const char *name, int flags, char **error, void *data) {
    (void)flags; (void)data;
    if (error) *error = NULL;
    return DeckMonoFindLibrary(name);
}

static void *DeckMonoLookup(void *handle, const char *symbol, char **error, void *data) {
    (void)data;
    if (error) *error = NULL;
    void *entry = DeckMonoFindExport(handle, symbol);
#if IDECK_RELEASE
    if (entry) entry = DeckServiceSymbol(&carried, symbol, entry);
#endif
    if (!entry && error) {
        static const char reason[] = "No matching export in verified native library";
        *error = deckMonoAllocate(sizeof reason);
        if (*error) memcpy(*error, reason, sizeof reason);
    }
    return entry;
}

bool DeckBindMonoLibraries(void *runtime) {
    typedef void *(*Register)(DeckMonoLoad, DeckMonoSymbol, DeckMonoClose, void *);
    Register install = (Register)dlsym(runtime, "mono_dl_fallback_register");
    deckMonoAllocate = dlsym(runtime, "monoeg_malloc");
    // Mono's default close merely releases its record if close_func is null.
    // These are already placed images, owned by the guest for its lifetime.
    return install && deckMonoAllocate && install(DeckMonoOpen, DeckMonoLookup, NULL, NULL);
}
