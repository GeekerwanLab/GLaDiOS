// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#import <Foundation/Foundation.h>
#include <errno.h>

// Game workers can fail before the main thread starts pumping UI events.
// Record only a numeric observation for the current launch. No callbacks
// into the game's code and no UI access from these threads.
@protocol DeckLaunchObserver <NSObject>
+ (void)observeDesktopService:(int32_t)service result:(int32_t)result;
@end

enum {
    DeckServiceSteam = 1, DeckServiceOpenGL = 2, DeckServiceExit = 3,
    DeckServiceFirstPress = 4, DeckServiceSteamClient = 5, DeckServiceMenuTest = 6,
    DeckServiceCoreCLR = 7
};

static void DeckObserveService(int32_t service, int32_t result) {
    int saved = errno;
    @autoreleasepool {
        Class<DeckLaunchObserver> listener = (Class)NSClassFromString(@"DeckMacLaunchObservation");
        if ([listener respondsToSelector:@selector(observeDesktopService:result:)])
            [listener observeDesktopService:service result:result];
    }
    errno = saved;
}
