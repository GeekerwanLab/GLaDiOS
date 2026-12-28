// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#import <Foundation/Foundation.h>
#include <assert.h>
#include "DeckDisplayProfile.inc"
#import "Adapters/DeckPasteboardItem.inc"

static void display(void) {
    CFUUIDRef (*create)(uint32_t) = DeckDesktopDeviceAPI("CGDisplayCreateUUIDFromDisplayID");
    uint32_t (*lookup)(CFUUIDRef) = DeckDesktopDeviceAPI("CGDisplayGetDisplayIDFromUUID");
    CFDictionaryRef (*info)(CFStringRef, CFUUIDRef) = DeckDesktopDeviceAPI("ColorSyncDeviceCopyDeviceInfo");
    assert(create && lookup && info);
    assert(!create(0) && !create(2) && !lookup(NULL));
    assert(!lookup((CFUUIDRef)CFSTR("not a display")));
    CFUUIDRef first = create(1);
    assert(first && lookup(first) == 1);
    CFStringRef label = CFUUIDCreateString(NULL, first);
    CFRelease(first);
    CFUUIDRef saved = CFUUIDCreateFromString(NULL, label);
    CFRelease(label);
    CFUUIDRef other = CFUUIDCreate(NULL);
    assert(saved && lookup(saved) == 1 && !lookup(other));

    // These imports refer to the address of a CFStringRef, not to a
    // string object masquerading as a pointer to a global variable.
    const char *keys[] = { "kColorSyncDisplayDeviceClass", "kColorSyncCustomProfiles",
        "kColorSyncFactoryProfiles", "kColorSyncDeviceDefaultProfileID", "kColorSyncDeviceProfileURL" };
    for (size_t n = 0; n < sizeof keys / sizeof keys[0]; ++n) {
        const CFStringRef *key = DeckDesktopDeviceAPI(keys[n]);
        assert(key && *key && CFGetTypeID(*key) == CFStringGetTypeID());
        assert(key == DeckDesktopDeviceAPI(keys[n]));
        for (size_t j = 0; j < n; ++j) {
            assert(!CFEqual(*key, *(const CFStringRef *)DeckDesktopDeviceAPI(keys[j])));
        }
    }
    assert(!info(*(const CFStringRef *)DeckDesktopDeviceAPI(keys[0]), saved));
    assert(!info(NULL, other));
    assert(!DeckDesktopDeviceAPI("CGDisplayCreateUUIDFromDisplayIDExtra"));
    assert(!DeckDesktopDeviceAPI("ColorSyncDeviceSetCustomProfiles"));
    CFRelease(other);
    CFRelease(saved);
}

static void services(void) {
    CFDictionaryRef (*session)(void) = DeckDesktopDeviceAPI("CGSessionCopyCurrentDictionary");
    CFURLRef (*extension)(CFAllocatorRef, CFStringRef) = DeckDesktopDeviceAPI("KextManagerCreateURLForBundleIdentifier");
    CFDictionaryRef (*loaded)(CFArrayRef, CFArrayRef) = DeckDesktopDeviceAPI("KextManagerCopyLoadedKextInfo");
    assert(session && extension && loaded);
    assert(!session() && !extension(NULL, CFSTR("example.unknown")));
    CFDictionaryRef empty = loaded(NULL, NULL);
    assert(empty && !CFDictionaryGetCount(empty));
    CFRelease(empty);
    assert(!DeckDesktopDeviceAPI("KextManagerLoadKextWithIdentifier"));
}

static void items(void) {
    NSPasteboardItem *a = [NSPasteboardItem new], *b = [NSPasteboardItem new];
    assert(![a setString:@"text" forType:@""]);
    assert(![a setData:nil forType:@"data"]);
    NSMutableString *key = [@"data" mutableCopy];
    NSMutableData *buffer = [NSMutableData dataWithBytes:"abc" length:3];
    assert([a setData:buffer forType:key]);
    [key setString:@"other"];
    [buffer setLength:0];
    assert([[a stringForType:@"data"] isEqual:@"abc"]);
    NSArray *snapshot = a.types;
    assert([a setString:@"sample" forType:@"text"]);
    assert([a setString:@"updated" forType:@"data"]);
    assert([snapshot isEqual:@[@"data"]]);
    assert(([a.types isEqual:@[@"data", @"text"]]));
    assert(([[a availableTypeFromArray:@[@"unknown", @"text", @"data"]] isEqual:@"text"]));
    assert(![a availableTypeFromArray:@[@"missing"]]);
    assert(!b.types.count && ![b dataForType:@"text"]);
    assert([[a stringForType:@"data"] isEqual:@"updated"]);
    assert([a setData:[NSData dataWithBytes:"\xFF" length:1] forType:@"binary"]);
    assert(![a stringForType:@"binary"]);
}

int main(void) {
    @autoreleasepool {
        display();
        services();
        items();
        puts("PASS: virtual display identity, unavailable desktop services and private item values");
    }
    return 0;
}
