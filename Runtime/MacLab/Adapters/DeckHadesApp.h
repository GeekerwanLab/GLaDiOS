// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import "AKSupport.h"
#import "AppKit.h"

static BOOL DeckHadesBundle(void) {
    const char *path = AKGuestBundlePath();
    return path && [@(path).lastPathComponent isEqualToString:@"Hades II.app"];
}

// The renderer requests sharedApplication before NSApplicationMain.
// Construct the correct singleton on that first call. Do not replace
// NSApp after the game has obtained references to it.
static Class DeckApplicationClass(Class requested) {
    if (requested != NSApplication.class || !DeckHadesBundle()) return requested;
    NSString *info = [@(AKGuestBundlePath()) stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSString *name = [NSDictionary dictionaryWithContentsOfFile:info][@"NSPrincipalClass"];
    Class candidate = name.length ? NSClassFromString(name) : Nil;
    return [candidate isSubclassOfClass:NSApplication.class] ? candidate : requested;
}

// Only this outlet of the pinned MainMenu.nib uses NSClassSwapper.
// Reject arbitrary class substitutions, including substitutions in
// unrelated nibs. Its NSCoder payload is empty.
static id DeckHadesDelegate(NSString *name, NSString *original) {
    if (!DeckHadesBundle() || ![name isEqual:@"AppDelegate"] || ![original isEqual:@"NSObject"]) return nil;
    Class cls = NSClassFromString(@"AppDelegate");
    if (![cls isSubclassOfClass:NSObject.class] ||
        ![cls instancesRespondToSelector:@selector(applicationDidFinishLaunching:)]) return nil;
    return [cls new];
}
