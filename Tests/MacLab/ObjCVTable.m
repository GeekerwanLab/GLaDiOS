// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include <dlfcn.h>
#include "GuestFixups.h"
#include "DeckRunnerBinding.h"

typedef struct { const GuestImage *image; void *const *host; } GuestBinder;
static int absentSentinel;
#define ABSENT_LIBRARY ((void *)&absentSentinel)
static NSString *native_profile_identifier = @"steam-macos";
static struct { GuestImage image; } guest;
static NSBundle *guest_bundle;

@interface FixtureBundle : NSObject
@property(copy) NSString *bundleIdentifier;
@property(copy) NSDictionary *infoDictionary;
@end
@implementation FixtureBundle @end

// Stand in for the signed adapter without loading a game or requiring a GPU.
static int entry;
void *DeckRunnerGLImport(const char *name) {
    return !strcmp(name, "glBegin") ? &entry : NULL;
}

static int windowEntry;
void *DeckWindowGLImport(const char *name) {
    return !strcmp(name, "glShaderSource") ? &windowEntry : NULL;
}
void *DeckContextGLImport(const char *name) {
    return !strcmp(name, "CGLGetCurrentContext") ? &windowEntry : NULL;
}

static void testWindowLoader(void) {
    assert(DeckSystemGLPath("/System/Library/Frameworks/OpenGL.framework/OpenGL"));
    assert(DeckSystemGLPath("/System/Library/Frameworks/OpenGL.framework/Versions/Current/OpenGL"));
    assert(!DeckSystemGLPath(NULL) && !DeckSystemGLPath("@rpath/OpenGL"));
    assert(!DeckSystemGLPath("/System/Library/Frameworks/OpenGL.framework/../OpenGL"));
    assert(!DeckSystemGLPath("/System/Library/Frameworks/OpenGLES.framework/OpenGLES"));
    assert(!DeckWindowBinding(NULL) && !DeckWindowBinding("gl") && !DeckWindowBinding("gluOrtho2D"));
    assert(!DeckWindowBinding("malloc") && !DeckWindowBinding("_glShaderSource"));
    assert(DeckWindowBinding("glShaderSource") == &windowEntry);
    assert(DeckWindowBinding("CGLGetCurrentContext") == &windowEntry);
    assert(!DeckWindowBinding("CGLCreateContext"));
    assert(!DeckWindowBinding("glBegin") && !DeckWindowBinding("gluOrtho2D"));
    assert(DeckWindowBinding("glMapBuffer") == (void *)DeckMapGLBuffer);
    assert(DeckWindowBinding("glMapBufferARB") == (void *)DeckMapGLBuffer);
    assert(!DeckWindowOverride("glBegin"));
    unsetenv("GLADIOS_MAC_LEGACY_GL");
    assert(!DeckWindowFunction("gluOrtho2D"));
    setenv("GLADIOS_MAC_LEGACY_GL", "1", 1);
    assert(DeckWindowFunction("gluOrtho2D"));
    unsetenv("GLADIOS_MAC_LEGACY_GL");
    assert(!DeckGraphicsBundle(NULL));
    CFStringRef identifier = CFSTR("com.apple.Foundation");
    assert(DeckGraphicsBundle(identifier) == CFBundleGetBundleWithIdentifier(identifier));
    CFBundleRef fixture = CFBundleGetMainBundle();
    assert(fixture && !DeckGraphicsFunction(NULL, CFSTR("glShaderSource")));
    atomic_store(&deckGraphics, fixture);
    assert(DeckGraphicsFunction(fixture, CFSTR("glShaderSource")) == &windowEntry);
    assert(DeckGraphicsFunction(fixture, CFSTR("CGLGetCurrentContext")) == &windowEntry);
    assert(DeckGraphicsFunction(fixture, CFSTR("glMapBuffer")) == (void *)DeckMapGLBuffer);
    assert(!DeckGraphicsFunction(fixture, NULL));
    atomic_store(&deckGraphics, NULL);
}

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

static void testRunner(void *host) {
    FixtureBundle *bundle = [FixtureBundle new];
    bundle.bundleIdentifier = @"com.tobyfox.deltarune";
    bundle.infoDictionary = @{@"CFBundleExecutable":@"Mac_Runner", @"NSPrincipalClass":@"YYApplication"};
    guest_bundle = (id)bundle;
    guest.image.dylib_count = 1;
    guest.image.dylibs[0] = "/System/Library/Frameworks/OpenGL.framework/Versions/A/OpenGL";
    void *handles[] = { host };
    GuestBinder binder = { &guest.image, handles };
    uint64_t value = 0;
    assert(resolve("_glBegin", 1, false, false, &value, &binder) && value == (uintptr_t)&entry);
    assert(resolve("_glShaderSource", 1, false, false, &value, &binder) && value == (uintptr_t)&windowEntry);
    assert(!resolve("_glUnknown", 1, false, false, &value, &binder));
    handles[0] = ABSENT_LIBRARY;
    assert(!resolve("_glBegin", 1, false, false, &value, &binder));
    handles[0] = host;
    native_profile_identifier = @"other";
    assert(!resolve("_glBegin", 1, false, false, &value, &binder));
    assert(!resolve("_glShaderSource", 1, false, false, &value, &binder));
    native_profile_identifier = @"steam-macos";
    bundle.bundleIdentifier = @"org.example.other";
    assert(resolve("_glShaderSource", 1, false, false, &value, &binder) && value == (uintptr_t)&windowEntry);
    assert(resolve("_glBegin", 1, false, false, &value, &binder) && value == (uintptr_t)&entry);
    bundle.infoDictionary = @{@"CFBundleExecutable":@"OtherApp", @"NSPrincipalClass":@"NSApplication"};
    assert(!resolve("_glBegin", 1, false, false, &value, &binder));
    assert(resolve("_glShaderSource", 1, false, false, &value, &binder) && value == (uintptr_t)&windowEntry);
    bundle.bundleIdentifier = @"com.tobyfox.deltarune";
    bundle.infoDictionary = @{@"CFBundleExecutable":@"Mac_Runner", @"NSPrincipalClass":@"YYApplication"};
    guest.image.dylibs[0] = "@rpath/OpenGL";
    assert(!resolve("_glBegin", 1, false, false, &value, &binder));
    assert(!resolve("_glShaderSource", 1, false, false, &value, &binder));
    guest_bundle = nil;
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
        testWindowLoader();
        testRunner(handles[slot]);
        dlclose(handles[slot]);
        dlclose(objc);
        gi_destroy(&image);
        puts("PASS: named Objective-C data binding, adjacent slots, missing, lazy and unrelated imports");
    }
}
