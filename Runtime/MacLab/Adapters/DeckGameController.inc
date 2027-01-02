// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// The standalone adapter keeps Tolkara's private notification names. Only
// expose the host's writable extended profile, never iOS keyboard / mouse
// connect events or the real controller on which the host is polling.
@protocol DeckMacGamepadSource
+ (id)guestProfile;
@optional
+ (void)claimGameController;
@end

extern NSString *const GCProductCategoryXboxOne;

// The writable snapshot belongs solely to this guest. Some games assign
// the player on the enumerated device and read it back through the profile.
// Keep one value on the snapshot without linking the real framework here.
@protocol DeckSnapshotController
@property(nonatomic) NSInteger playerIndex;
@end
@protocol DeckSnapshotProfile
@property(nonatomic, readonly) id<DeckSnapshotController> controller;
@end

@interface DeckGuestController : AKStubObject
@property(nonatomic, strong) id<DeckSnapshotProfile> extendedGamepad;
@property(atomic) NSInteger playerIndex;
@end

@implementation DeckGuestController {
    id<DeckSnapshotProfile> _extendedGamepad;
}
+ (instancetype)current {
    Class<DeckMacGamepadSource> source = (Class)NSClassFromString(@"DeckMacGamepad");
    id profile = [source guestProfile];
    if (!profile) return nil;
    // A desktop game may enumerate from a worker before opening its window.
    static DeckGuestController *controller;
    @synchronized (self) {
        if (!controller || controller->_extendedGamepad != profile) {
            controller = [self new];
            controller->_extendedGamepad = profile;
            controller.playerIndex = -1;
        }
        return controller;
    }
}
+ (NSArray *)controllers {
    id controller = self.current;
    return controller ? @[controller] : @[];
}
- (id<DeckSnapshotProfile>)extendedGamepad {
    @synchronized (self) {
        if (_extendedGamepad) {
            Class<DeckMacGamepadSource> source = (Class)NSClassFromString(@"DeckMacGamepad");
            if ([(id)source respondsToSelector:@selector(claimGameController)])
                [source claimGameController];
        }
        return _extendedGamepad;
    }
}
- (void)setExtendedGamepad:(id<DeckSnapshotProfile>)extendedGamepad {
    @synchronized (self) {
        _extendedGamepad = extendedGamepad;
    }
}
- (NSInteger)playerIndex {
    @synchronized (self) {
        id<DeckSnapshotController> snapshot = _extendedGamepad.controller;
        return snapshot ? snapshot.playerIndex : -1;
    }
}
- (void)setPlayerIndex:(NSInteger)index {
    @synchronized (self) {
        _extendedGamepad.controller.playerIndex = index;
    }
}
- (id)physicalInputProfile { return self.extendedGamepad; }
- (NSString *)productCategory { return GCProductCategoryXboxOne; }
- (NSString *)vendorName { return @"Xbox Wireless Controller"; }
- (id)haptics { return nil; }
@end
