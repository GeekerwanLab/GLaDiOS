// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#include <assert.h>
#include "GuestLink.h"
static GuestLinkSet carried;
static int sample(void) { return 55; }
static void *placed_symbol(size_t slot, size_t index, const char *name, bool first) {
    assert(slot == 0 && first && index == 1);
    return !strcmp(name, "Sample") ? (void *)sample : NULL;
}
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t pc) {
    assert(set == &carried);
    return pc == (uintptr_t)sample ? &carried.libraries[0] : NULL;
}
#include "DeckMonoNative.inc"

int main(void) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *dir = [root stringByAppendingPathComponent:@"Demo.app/Contents/Frameworks"];
        assert([files createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *actual = [dir.stringByResolvingSymlinksInPath stringByAppendingPathComponent:@"libmono-native.dylib"];
        const char *dll = [dir stringByAppendingPathComponent:@"libmono-native.dll"].fileSystemRepresentation;
        char *path = strdup(actual.fileSystemRepresentation);
        carried.libraries[0].path = path;
        carried.libraries[1].path = "/Demo.app/Contents/PlugIns/Render.bundle/Contents/MacOS/libRender.dylib";
        carried.libraries[2].path = "/Demo.app/Contents/Frameworks/libcoreclr.dylib";
        carried.count = 3;
        void *library = DeckMonoFindLibrary(dll);
        assert(library && library == &carried.libraries[0]);
        assert(library == DeckMonoFindLibrary("mono-native"));
        assert(library == DeckMonoFindLibrary("libmono-native.dll"));
        assert(library == DeckMonoFindLibrary("libmono-native.dylib"));
        assert(!DeckMonoFindLibrary("../libmono-native.dll"));
        assert(!DeckMonoFindLibrary("/libmono-native.dll"));
        assert(!DeckMonoFindLibrary("libcoreclr.dylib"));
        assert(!DeckMonoFindLibrary("libSystem.Native"));
        assert(DeckMonoFindLibrary("Render") == &carried.libraries[1]);
        assert(!DeckMonoFindExport(&path, "Sample"));
        assert(!DeckMonoFindExport(library, "Unknown"));
        assert(DeckMonoFindExport(library, "Sample") == sample);
        carried.libraries[3].path = "/Other.app/Contents/Frameworks/libmono-native.dylib";
        carried.count++;
        assert(!DeckMonoFindLibrary("libmono-native"));
        assert(DeckMonoFindLibrary(dll) == library);
        free(path);
        assert([files removeItemAtPath:root error:NULL]);
        puts("PASS: Mono framework aliases, verified client exports, missing, ambiguous and outside paths");
    }
}
