// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <assert.h>
#include <dlfcn.h>
#include <unistd.h>
#include "GuestLink.h"

static bool guestCaller, case_insensitive_files = true;
static bool inside(const void *address, size_t size) { return guestCaller && address && size == 1; }
static unsigned registryCalls, bufferCalls;
static bool omitAdapter;
static void registry(void) {
    ++registryCalls;
}
static void buffers(bool (*caller)(const void *, size_t)) {
    assert(caller == inside);
    ++bufferCalls;
}
static void *lookup(void *handle, const char *name) {
    assert(handle == RTLD_DEFAULT);
    assert(!strcmp(name, "DeckEnableStrayRegistry") || !strcmp(name, "DeckEnableStrayBuffers"));
    if (omitAdapter) return NULL;
    return !strcmp(name, "DeckEnableStrayRegistry") ? (void *)registry : (void *)buffers;
}
#define dlsym lookup
#include "DeckCaseVolume.inc"
#undef dlsym

// Simulate a case-sensitive volume even on a default macOS installation.
// Use the actual Foundation URL class and the product's installed method.
static int calls;
static bool fail, unavailable;
static BOOL resource(NSURL *url, SEL selector, id __autoreleasing *out,
                     NSURLResourceKey key, NSError **error) {
    assert(url && selector == @selector(getResourceValue:forKey:error:) && key);
    ++calls;
    if (fail) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];
        return NO;
    }
    if (out) *out = unavailable ? nil : @YES;
    return YES;
}

static void check(NSURL *url, NSURLResourceKey key, BOOL expected) {
    calls = 0;
    NSNumber *value = nil;
    assert([url getResourceValue:&value forKey:key error:nil]);
    assert(calls == 1 && [value isEqual:@(expected)]);
}

// Feed the pinned resolver a directory listing with macOS case semantics
// disabled. The placed-image check below uses the real file and link set.
static int listings;
static bool duplicate;
static int exists(const char *path, void *context) {
    (void)context;
    return !strcmp(strrchr(path, '/'), "/libAPEX.dylib") ? ENOENT : 0;
}
static bool list(const char *path, void (*add)(const char *, void *), void *state, void *context) {
    assert(!strcmp(path, context));
    ++listings;
    add("libApex.dylib", state);
    if (duplicate) add("libapex.dylib", state);
    return true;
}

// A new game gets no special volume or GPU behavior. Only the exact
// installation prefix can be skipped when the parent cannot be queried.
static int containerExists(const char *path, void *context) {
    if (strncmp(path, context, strlen(context))) return EACCES;
    return !strcmp(strrchr(path, '/'), "/libAPEX.dylib") ? ENOENT : 0;
}

static void checkDefault(char *root) {
    NSString *folder = [NSString stringWithUTF8String:root];
    NSString *program = [folder stringByAppendingPathComponent:@"New.app/Contents/MacOS/New"];
    NSString *neighbor = [folder stringByAppendingString:@"2/New.app/Contents/MacOS/New"];
    const char *path = [folder stringByAppendingPathComponent:@"libAPEX.dylib"].fileSystemRepresentation;
    char found[PATH_MAX];
    GPFiles files = {containerExists, list, root};
    DeckConfigureReadRoot(500, nil, nil, NO);
    DeckConfigureReadRoot(501, program, @{neighbor: @1}, NO);
    DeckConfigureReadRoot(502, neighbor, @{neighbor: @1}, NO);
    assert(!gp_case_insensitive(&files, path, found, sizeof found));
    DeckConfigureReadRoot(503, program, @{program: @1}, NO);
    assert(gp_case_insensitive(&files, path, found, sizeof found));
    assert(!strcmp(strrchr(found, '/'), "/libApex.dylib"));
    assert(!DeckCaseWorkingDirectory(root) && !DeckUsesStrayProfile());
    assert(!DeckCaseLibrary(&files, "./libAPEX.dylib", found, sizeof found));
    assert(listings == 1);
    listings = 0;
}

static void checkLibrary(char *root) {
    char placed[PATH_MAX], found[PATH_MAX];
    assert((size_t)snprintf(placed, sizeof placed, "%s/libApex.dylib", root) < sizeof placed);
    FILE *f = fopen(placed, "wx");
    assert(f && !fclose(f));
    GPFiles files = {exists, list, root};
    const char *path = "../libAPEX.dylib";
    DeckSetReadRoot(root, DeckReadRunner);
    assert(!DeckCaseLibrary(&files, path, found, sizeof found));
    DeckSetReadRoot(root, DeckReadUnreal);
    for (const char **bad = (const char *[]){"../libApex.dylib", "../libAPEX.txt", "libAPEX.dylib",
            "@rpath/libAPEX.dylib", "/libAPEX.dylib", "../../Game2/libAPEX.dylib", NULL}; *bad; ++bad)
        assert(!DeckCaseLibrary(&files, *bad, found, sizeof found));
    assert(!symlink("../../Game2", "outside"));
    assert(!DeckCaseLibrary(&files, "outside/libAPEX.dylib", found, sizeof found));
    assert(!listings);
    duplicate = true;
    assert(!DeckCaseLibrary(&files, path, found, sizeof found));
    duplicate = false;
    assert(DeckCaseLibrary(&files, path, found, sizeof found) && !strcmp(found, placed));
    assert(listings == 2);
    GuestLinkSet set = {.root = root, .executable = "/unused"};
    size_t index = 0;
    assert(!gl_placed(&set, NULL, NULL, found, &index));
    set.libraries[0].path = placed;
    set.count = 1;
    assert(gl_placed(&set, NULL, NULL, found, &index) && index == 1);
    DeckSetReadRoot(root, DeckReadStray);
    assert(DeckCaseLibrary(&files, path, found, sizeof found) && !strcmp(found, placed));
    assert(!unlink(placed));
    assert(!gl_placed(&set, NULL, NULL, found, &index));
}

int main(void) {
    @autoreleasepool {
        NSString *stray = @"/Game/Stray.app/Contents/MacOS/Stray-Mac-Shipping";
        NSString *runner = @"/Game/DELTARUNE.app/Contents/MacOS/Mac_Runner";
        assert(DeckReadPolicyForProgram(1332010, stray) == DeckReadStray);
        for (NSNumber *edition in @[@1671210, @1690940]) {
            uint32_t app = edition.unsignedIntValue;
            assert(DeckReadPolicyForProgram(app, runner) == DeckReadRunner);
            assert(DeckReadPolicyForProgram(app, stray) == DeckReadDefault);
            assert(DeckReadPolicyForProgram(app, nil) == DeckReadDefault);
            assert(DeckReadPolicyForProgram(app, [runner stringByAppendingString:@".old"]) == DeckReadDefault);
        }
        assert(DeckReadPolicyForProgram(111, runner) == DeckReadDefault);
        assert(DeckReadPolicyForProgram(1332010, runner) == DeckReadDefault);
        assert(DeckReadPolicyForProgram(1332010, nil) == DeckReadDefault);
        assert(DeckReadPolicyForProgram(1332010, [stray stringByAppendingString:@".old"]) == DeckReadDefault);
        assert(DeckReadPolicyForLayout(1332010, stray, YES) == DeckReadStray);
        assert(DeckReadPolicyForLayout(1690940, runner, YES) == DeckReadRunner);
        assert(DeckReadPolicyForLayout(9, nil, YES) == DeckReadDefault);
        assert(DeckReadPolicyForLayout(9, stray, NO) == DeckReadDefault);
        assert(DeckReadPolicyForLayout(9, stray, YES) == DeckReadUnreal);
        assert(DeckReadPolicyForLayout(9, @"/Game/New.APP/Contents/MacOS/Client", YES) == DeckReadUnreal);
        assert(DeckReadPolicyForLayout(9, @"/Game/New/Contents/MacOS/Client", YES) == DeckReadDefault);
        assert(DeckReadPolicyForLayout(9, @"/Game/Standalone", YES) == DeckReadDefault);
        assert(DeckReadPolicyForRunner(42, @"/Game/AnyGM.app/Contents/MacOS/Runner", NO, YES) == DeckReadRunner);
        assert(DeckReadPolicyForRunner(42, @"/Game/AnyGM.app/Contents/MacOS/Runner", YES, YES) == DeckReadRunner);
        assert(DeckReadPolicyForRunner(42, @"/Game/AnyGM.app/Contents/MacOS/Runner", NO, NO) == DeckReadDefault);
        assert(DeckReadPolicyForRunner(42, @"/Game/AnyGM/Contents/MacOS/Runner", NO, YES) == DeckReadDefault);
        NSString *directory = NSFileManager.defaultManager.currentDirectoryPath;
        NSString *root = [directory stringByAppendingPathComponent:@"Game"];
        NSString *bundle = [root stringByAppendingPathComponent:@"Stray.app"];
        NSString *neighbor = [directory stringByAppendingPathComponent:@"Game2"];
        assert([NSFileManager.defaultManager createDirectoryAtPath:bundle
                                     withIntermediateDirectories:YES attributes:nil error:nil]);
        assert([NSFileManager.defaultManager createDirectoryAtPath:neighbor
                                     withIntermediateDirectories:NO attributes:nil error:nil]);
        char physical[PATH_MAX];
        assert(realpath(root.fileSystemRepresentation, physical));
        assert(!chdir(physical));
        checkDefault(physical);
        NSURL *url = [NSURL fileURLWithPath:root isDirectory:YES];
        NSURL *nested = [NSURL fileURLWithPath:bundle isDirectory:YES];
        NSURL *other = [NSURL fileURLWithPath:neighbor isDirectory:YES];
        NSURLResourceKey key = NSURLVolumeSupportsCaseSensitiveNamesKey;
        Method method = class_getInstanceMethod(object_getClass(url), @selector(getResourceValue:forKey:error:));
        IMP original = method_setImplementation(method, (IMP)resource);
        DeckInstallGameAdapters();
        guestCaller = true;
        check(url, key, YES);
        DeckSetReadRoot(physical, DeckReadRunner);
        DeckInstallGameAdapters();
        assert(!registryCalls && !bufferCalls);
        check(url, key, YES);
        NSString *program = [[NSString stringWithUTF8String:physical]
            stringByAppendingPathComponent:@"Unknown.app/Contents/MacOS/Game-Mac-Shipping"];
        DeckConfigureReadRoot(9, program, @{program: @1}, YES);
        assert(DeckUsesUnrealReads() && !DeckUsesStrayProfile());
        omitAdapter = true;
        DeckInstallGameAdapters();
        assert(!registryCalls && !bufferCalls);
        omitAdapter = false;
        DeckInstallGameAdapters();
        assert(registryCalls == 1 && !bufferCalls);
        assert(!DeckUseRunnerBundleAlias(bundle.fileSystemRepresentation));
        check(url, key, NO);
        check(url, NSURLIsDirectoryKey, YES);
        check(nested, key, YES);
        check(other, key, YES);
        check([NSURL fileURLWithPath:root isDirectory:NO], key, YES);
        guestCaller = false;
        check(url, key, YES);
        guestCaller = true;
        case_insensitive_files = false;
        check(url, key, YES);
        case_insensitive_files = true;
        fail = true;
        NSError *error = nil;
        NSNumber *value = nil;
        assert(![url getResourceValue:&value forKey:key error:&error]);
        assert(error.code == EACCES && !value);
        fail = false;
        unavailable = true;
        assert([url getResourceValue:&value forKey:key error:nil] && !value);
        unavailable = false;
        assert(!chdir(bundle.fileSystemRepresentation));
        check(nested, key, NO);
        checkLibrary(physical);
        DeckInstallGameAdapters();
        assert(registryCalls == 2 && bufferCalls == 1);
        check(nested, key, NO);
        check(url, key, YES);
        assert(!chdir(neighbor.fileSystemRepresentation));
        check(other, key, YES);
        assert(!chdir(directory.fileSystemRepresentation));
        method_setImplementation(method, original);
        puts("PASS: working volume confined to guest reads in the verified game directory");
    }
}
