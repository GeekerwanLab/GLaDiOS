// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Fallbacks for the one virtual display created by the Mac adapter.
// This UUID identifies the same virtual port in every installation. It
// contains no physical display, account, or host identifiers.
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>

static CFUUIDRef DeckCreateDisplayUUID(uint32_t display) {
    if (display != 1) return NULL;
    const CFUUIDBytes port = {
        0x47, 0x4c, 0x61, 0x44, 0x69, 0x4f, 0x53, 0x01,
        0x9a, 0x2e, 0x4f, 0x61, 0x63, 0x01, 0x00, 0x01,
    };
    return CFUUIDCreateFromUUIDBytes(NULL, port);
}

static uint32_t DeckDisplayFromUUID(CFUUIDRef uuid) {
    if (!uuid || CFGetTypeID(uuid) != CFUUIDGetTypeID()) return 0;
    CFUUIDRef main = DeckCreateDisplayUUID(1);
    if (!main) return 0;
    bool equal = CFEqual(uuid, main);
    CFRelease(main);
    return equal ? 1 : 0;
}

static CFDictionaryRef DeckColorDeviceInfo(CFStringRef deviceClass, CFUUIDRef identifier) {
    // There is no registered ColorSync device or ICC profile file on the
    // virtual port. A null result lets the caller use its working space.
    (void)deviceClass;
    (void)identifier;
    return NULL;
}

// Mobile applications have no console login or kernel extension catalog.
// Return absence without asking for session data or scanning the host.
static CFDictionaryRef DeckNoConsoleSession(void) { return NULL; }
static CFURLRef DeckNoExtensionURL(CFAllocatorRef allocator, CFStringRef identifier) {
    (void)allocator; (void)identifier;
    return NULL;
}
static CFDictionaryRef DeckNoExtensions(CFArrayRef identifiers, CFArrayRef keys) {
    (void)identifiers; (void)keys;
    return CFDictionaryCreate(NULL, NULL, NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                              &kCFTypeDictionaryValueCallBacks);
}

static void *DeckDesktopDeviceAPI(const char *name) {
    if (!strcmp(name, "CGSessionCopyCurrentDictionary")) return (void *)DeckNoConsoleSession;
    if (!strcmp(name, "KextManagerCreateURLForBundleIdentifier")) return (void *)DeckNoExtensionURL;
    if (!strcmp(name, "KextManagerCopyLoadedKextInfo")) return (void *)DeckNoExtensions;
    if (!strcmp(name, "CGDisplayCreateUUIDFromDisplayID")) return (void *)DeckCreateDisplayUUID;
    if (!strcmp(name, "CGDisplayGetDisplayIDFromUUID")) return (void *)DeckDisplayFromUUID;
    if (!strcmp(name, "ColorSyncDeviceCopyDeviceInfo")) return (void *)DeckColorDeviceInfo;
    static const CFStringRef custom = CFSTR("kColorSyncCustomProfiles");
    static const CFStringRef factory = CFSTR("kColorSyncFactoryProfiles");
    static const CFStringRef display = CFSTR("kColorSyncDisplayDeviceClass");
    static const CFStringRef defaultID = CFSTR("kColorSyncDeviceDefaultProfileID");
    static const CFStringRef profileURL = CFSTR("kColorSyncDeviceProfileURL");
    if (!strcmp(name, "kColorSyncCustomProfiles")) return (void *)&custom;
    if (!strcmp(name, "kColorSyncFactoryProfiles")) return (void *)&factory;
    if (!strcmp(name, "kColorSyncDisplayDeviceClass")) return (void *)&display;
    if (!strcmp(name, "kColorSyncDeviceDefaultProfileID")) return (void *)&defaultID;
    if (!strcmp(name, "kColorSyncDeviceProfileURL")) return (void *)&profileURL;
    return NULL;
}
