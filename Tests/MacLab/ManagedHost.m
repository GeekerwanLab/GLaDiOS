// SPDX-License-Identifier: GPL-3.0-only
// Only synthetic file names and host functions are used in this test.
#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include "DeckCLRHost.m"
static unsigned calls, reports;
static int32_t latest;
bool DeckMacDigestMatches(const char *path, FILE *stream, NSString *digest) {
    (void)path; (void)stream; (void)digest;
    assert(0);
    return false;
}
void DeckMacRuntimeIssue(int32_t kind, int32_t code) {
    assert(kind == 9);
    reports++;
    latest = code;
}
const void *DeckCLRNative(const char *module, const char *symbol) {
    (void)module; (void)symbol;
    return NULL;
}
static int32_t lookup(void *handle, uint32_t index, const char *assembly,
                      const char *type, const char *name, void **entry) {
    assert(handle == &calls && index == 17);
    assert(!strcmp(assembly, "Example") && !strcmp(type, "GodotPlugins.Game.Main"));
    assert(!strcmp(name, "InitializeFromGameProject"));
    calls++;
    *entry = &reports;
    return 0;
}
int main(void) {
    @autoreleasepool {
        assert(DeckCLRConfigure(@"/Example.app/Contents/MacOS/Example", @{}, @{}) == 0);
        assert(DeckCLRConfigure(@"/Example.app/Contents/MacOS/Example", @{}, @{@"/bad.dll": @"short"}) == 7);
        assert(!DeckCLRImport("/fake/libcoreclr.dylib", "coreclr_initialize"));
        assert(startMobile(NULL, NULL, 0, NULL, NULL, NULL, NULL) < 0);
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSFileManager *files = NSFileManager.defaultManager;
        assert([files createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL]);
        NSString *dll = [folder stringByAppendingPathComponent:@"Example.dll"];
        assert([files createFileAtPath:dll contents:[NSData data] attributes:nil]);
        deckCLRSDK = folder;
        deckCLRFolder = folder;
        deckCLREntry = @"Example";
        deckCLRType = @"GodotPlugins.Game.Main, Example";
        managedInstance = &calls;
        managedDomain = 17;
        mobileDelegate = lookup;
        char buffer[PATH_MAX] = {0};
        assert(sdkProperty("UNKNOWN", NULL, 0, NULL) == SIZE_MAX);
        const char *name = "SYSTEM_CORELIB_DIRECTORY";
        size_t length = sdkProperty(name, buffer, 1, NULL);
        assert(length > 1 && !buffer[0] && length == sdkProperty(name, buffer, sizeof buffer, NULL));
        assert(!strcmp(buffer, folder.fileSystemRepresentation));
        DeckNativeRequest req = {sizeof req, dll.fileSystemRepresentation, compositeName};
        DeckNativeImage image = {.size = sizeof image};
        assert(!nativeImage(&req, &image));
        composite = (DeckNativeImage){sizeof composite, &calls, 128, &reports};
        assert(nativeImage(&req, &image) && image.length == 128 && image.header == &calls);
        req.owner = "unbundled.dylib";
        assert(!nativeImage(&req, &image));
        req.owner = compositeName;
        req.assembly = "/other/Example.dll";
        assert(!nativeImage(&req, &image));
        void *target = NULL;
        assert(!createMobileDelegate(managedInstance, 17, "System.Private.CoreLib",
                                     "Internal.Runtime.InteropServices.ComponentActivator",
                                     "LoadAssemblyAndGetFunctionPointer", &target));
        assert(target == gameDelegate && reports == 1 && latest == 4);
        const char *type = deckCLRType.UTF8String, *method = "InitializeFromGameProject";
        const char *unmanaged = (const char *)-1;
        const char *path = dll.fileSystemRepresentation;
        assert(gameDelegate(path, type, "Unknown", unmanaged, NULL, &target) < 0 && !target);
        assert(gameDelegate(path, type, method, NULL, NULL, &target) < 0 && !target);
        assert(gameDelegate("/tmp/Other.dll", type, method, unmanaged, NULL, &target) < 0 && !target);
        assert(gameDelegate(path, "Other", method, unmanaged, NULL, &target) < 0 && !target);
        assert(!calls && latest < 0);
        assert(!gameDelegate(path, type, method, unmanaged, NULL, &target));
        assert(calls == 1 && target == &reports && latest == 6);
        assert([files removeItemAtPath:folder error:NULL]);
        puts("PASS: mobile managed SDK paths, component name, delegate type and entry validation");
    }
}
