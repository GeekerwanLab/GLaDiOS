// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <GameController/GameController.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#include <assert.h>

// Exercise the generated standalone adapter through the same library-local
// class symbols a guest imports. Keep the real framework loaded beside it.
@interface DeckMacGamepad : NSObject
@end
static GCExtendedGamepad *profile;
static int claimCount;
@implementation DeckMacGamepad
+ (id)guestProfile { return profile; }
+ (void)claimGameController { claimCount++; }
@end

int main(void) {
    @autoreleasepool {
        Class system = GCController.class;
        void *library = dlopen("./controller.dylib", RTLD_NOW | RTLD_LOCAL);
        assert(library);
        Class guest = (__bridge Class)dlsym(library, "OBJC_CLASS_$_GCController");
        assert(guest && guest != system && NSClassFromString(@"GCController") == system);
        assert((__bridge Class)dlsym(library, "OBJC_METACLASS_$_GCController") == object_getClass(guest));
        for (NSString *name in @[@"GCControllerDidConnectNotification", @"GCControllerDidDisconnectNotification",
                                 @"GCMouseDidConnectNotification", @"GCKeyboardDidConnectNotification"]) {
            NSString *__unsafe_unretained *isolated = (NSString *__unsafe_unretained *)dlsym(library, name.UTF8String);
            NSString *__unsafe_unretained *native = (NSString *__unsafe_unretained *)dlsym(RTLD_DEFAULT, name.UTF8String);
            assert(isolated && native && ![*isolated isEqual:*native]);
        }
        assert([guest controllers].count == 0 && [guest current] == nil);
        GCController *source = [GCController controllerWithExtendedGamepad];
        profile = source.extendedGamepad;
        assert(profile);
        GCController *pad = [guest current];
        assert(pad && pad != source && [guest controllers].count == 1 && [guest controllers].firstObject == pad);
        assert([pad.productCategory isEqual:GCProductCategoryXboxOne]);
        assert(claimCount == 0);
        assert(pad.playerIndex == GCControllerPlayerIndexUnset && claimCount == 0);
        assert(profile.controller == source && profile.controller.playerIndex == GCControllerPlayerIndexUnset);
        profile.controller.playerIndex = GCControllerPlayerIndex2;
        assert([guest current].playerIndex == GCControllerPlayerIndex2 && claimCount == 0);
        pad.playerIndex = GCControllerPlayerIndex1;
        assert(profile.controller.playerIndex == GCControllerPlayerIndex1 && claimCount == 0);
        assert(pad.extendedGamepad == profile && claimCount == 1);
        assert(pad.physicalInputProfile == profile && claimCount == 2);
        assert(!pad.haptics);
        [profile.buttonA setValue:1];
        assert([guest current].extendedGamepad.buttonA.pressed);
        assert([guest controllers].firstObject.playerIndex == GCControllerPlayerIndex1);
        assert(![[system controllers] containsObject:pad]);
        // A worker polling the guest must see the same player and profile.
        dispatch_apply(64, DISPATCH_APPLY_AUTO, ^(size_t iteration) {
            @autoreleasepool {
                GCController *current = iteration % 2 ? [guest current] : [guest controllers].firstObject;
                assert(current == pad && current.extendedGamepad == profile);
                assert(current.playerIndex == GCControllerPlayerIndex1);
            }
        });
        profile = nil;
        assert([guest controllers].count == 0 && ![guest current]);
        // Publishing another session must not reuse the last player or held button.
        GCController *next = [GCController controllerWithExtendedGamepad];
        profile = next.extendedGamepad;
        GCController *replacement = [guest current];
        assert(replacement && replacement != pad && replacement.extendedGamepad == profile);
        assert(replacement.playerIndex == GCControllerPlayerIndexUnset && !profile.buttonA.pressed);
        assert(next.playerIndex == GCControllerPlayerIndexUnset && source.playerIndex == GCControllerPlayerIndex1);
        assert([guest controllers].firstObject == replacement);
        puts("PASS: isolated Mac GameController symbols, discovery, Xbox identity and shared extended input");
    }
}
