// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include <dlfcn.h>
#include "GuestFixups.h"

typedef struct { const GuestImage *image; void *const *host; } GuestBinder;
static int absent;
#define ABSENT_LIBRARY ((void *)&absent)
static NSString *native_profile_identifier = @"steam-macos";

// Isolate the named host lookup after hooks and carried libraries declined.
// A miss must not count as success on the strength of a null address alone.
static bool resolve(const char *symbol, int ordinal, bool weak, bool lazy, uint64_t *value, void *context) {
    const GuestBinder *binder = context;
    const char *name = symbol[0] == '_' ? symbol + 1 : symbol;
    void *pointer = NULL;
#include "NamedHost.inc"
    *value = (uintptr_t)pointer;
    return pointer || weak;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        GuestImage image = {0};
        char error[256];
        assert(argc == 2 && gi_load_library("field.dylib", &image, error, sizeof error));
        assert(image.chained_fixups == !strcmp(argv[1], "fixup_chains"));
        void *handles[GI_MAX_DYLIBS] = {0};
        int slot = -1;
        for (size_t i = 0; i < image.dylib_count; ++i)
            if (!strcmp(image.dylibs[i], "/usr/lib/libobjc.A.dylib")) slot = (int)i;
        assert(slot >= 0);
        void *objc = dlopen(image.dylibs[slot], RTLD_NOW | RTLD_GLOBAL);
        assert(objc);
        handles[slot] = objc;
        GuestBinder binder = {&image, handles};
        GIExport field;
        assert(gi_export(&image, "_fields", &field, error, sizeof error) == GI_EXPORT_FOUND);
        (void)dlerror();
        void *address = dlsym(objc, "_objc_empty_vtable");
        assert(!dlerror());
        assert(!dlsym(objc, "fixture_missing_symbol")); // stale error
        GFStats stats;
        assert(gf_apply(&image, GM_PAGE_SIZE, resolve, &binder, &stats, error, sizeof error));
        uint64_t fields[3], value;
        assert(stats.binds == 1 && !stats.rebases);
        assert(gm_read(&image.memory, field.address, fields, sizeof fields) == GM_OK);
        assert(fields[0] == 42 && fields[1] == (uintptr_t)address && fields[2] == 73);
        const char *symbol = "__objc_empty_vtable";
        assert(!resolve(symbol, 0, false, false, &value, &binder));
        assert(!resolve("__objc_empty_vtable_extra", slot+1, false, false, &value, &binder));
        assert(resolve(symbol, slot+1, false, true, &value, &binder) == (address != NULL));
        native_profile_identifier = @"other";
        assert(resolve(symbol, slot+1, false, false, &value, &binder) == (address != NULL));
        native_profile_identifier = @"steam-macos";
        char *provider = image.dylibs[slot];
        image.dylibs[slot] = "@rpath/libobjc.A.dylib";
        assert(resolve(symbol, slot+1, false, false, &value, &binder) == (address != NULL));
        image.dylibs[slot] = provider;
        handles[slot] = ABSENT_LIBRARY;
        assert(!resolve(symbol, slot+1, false, false, &value, &binder));
        assert(resolve(symbol, slot+1, true, false, &value, &binder) && !value);
        handles[slot] = dlopen("/usr/lib/libz.1.dylib", RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
        assert(handles[slot] && !resolve(symbol, slot+1, false, false, &value, &binder));
        dlclose(handles[slot]);
        dlclose(objc);
        gi_destroy(&image);
        puts("PASS: named Objective-C data binding, adjacent slots, missing, lazy and unrelated imports");
    }
}
