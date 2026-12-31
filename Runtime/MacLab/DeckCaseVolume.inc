// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Unreal asks about the working directory before it opens any assets.
// Expose the guest reader's name lookup policy only for that directory.
// Do not cache a different volume property on a URL shared with the host.
#include "DeckCaseRoot.h"
#include <dlfcn.h>
typedef BOOL (*DeckResourceGetter)(NSURL *, SEL, id __autoreleasing *, NSURLResourceKey, NSError **);
static DeckResourceGetter deckResourceGetter;

static BOOL deckGuestResource(NSURL *url, SEL selector, id __autoreleasing *value,
                              NSURLResourceKey key, NSError **error) {
    BOOL ok = deckResourceGetter(url, selector, value, key, error);
    if (ok && value && key == NSURLVolumeSupportsCaseSensitiveNamesKey && *value &&
        inside(__builtin_return_address(0), 1) && case_insensitive_files &&
        url.isFileURL && url.hasDirectoryPath && DeckCaseWorkingDirectory(url.fileSystemRepresentation))
        *value = @NO;
    return ok;
}

static void DeckInstallCaseVolume(void) {
    if (deckResourceGetter) return;
    NSURL *directory = [NSURL fileURLWithPath:NSFileManager.defaultManager.currentDirectoryPath isDirectory:YES];
    Method method = class_getInstanceMethod(object_getClass(directory), @selector(getResourceValue:forKey:error:));
    if (!method) return;
    deckResourceGetter = (DeckResourceGetter)method_getImplementation(method);
    method_setImplementation(method, (IMP)deckGuestResource);
}

// The adapters are separate images. Register after the signed dependencies
// are loaded, before any guest entry point. No host environment switch.
static void DeckInstallGameAdapters(void) {
    if (DeckUsesUnrealReads()) DeckInstallCaseVolume();
    // A shared file layout says nothing about shaders or driver metadata.
    if (!DeckUsesStrayProfile()) return;
    void (*registry)(void) = dlsym(RTLD_DEFAULT, "DeckEnableStrayRegistry");
    void (*buffers)(bool (*)(const void *, size_t)) = dlsym(RTLD_DEFAULT, "DeckEnableStrayBuffers");
    if (registry) registry();
    if (buffers) buffers(inside);
}
