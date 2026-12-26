// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include "GuestLink.h"

static GuestLinkSet carried;
static unsigned lookup, calls, reports, label;
static BOOL available;
static bool running(void) {
    ++calls;
    errno = EAGAIN;
    return available;
}
static void *placed_symbol(size_t slot, size_t i, const char *symbol, bool first) {
    assert(slot == 0 && first && i == 1);
    ++lookup;
    return !strcmp(symbol, "SteamAPI_IsSteamRunning") ? (void *)running : NULL;
}
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t address) {
    assert(set == &carried && address == (uintptr_t)running);
    return &carried.libraries[label];
}
#include <pthread.h>
#include "DeckManagedNative.inc"

@interface DeckMacLaunchObservation : NSObject <DeckLaunchObserver> @end
@implementation DeckMacLaunchObservation
+ (void)observeDesktopService:(int32_t)kind result:(int32_t)code {
    assert(kind == DeckServiceSteamClient && code == (available ? 1 : 0));
    assert(NSThread.isMainThread == (reports < 2));
    ++reports;
    errno = EDOM;
}
@end

static void *checkWorker(void *context) {
    @autoreleasepool {
        bool (*observe)(void) = context;
        available = NO;
        assert(!observe() && errno == EAGAIN);
        available = YES;
        assert(observe() && errno == EAGAIN);
    }
    return NULL;
}

int main(void) {
    const char *s = "SteamAPI_IsSteamRunning";
    assert(!DeckCLRNative(NULL, s) && !DeckCLRNative("steam_api", NULL));
    assert(!DeckCLRNative("steam_api", s));
    carried.libraries[0].path = "/root/libsteam_api.dylib";
    carried.count = 1;
    assert(!DeckCLRNative("/root/libsteam_api.dylib", s));
    assert(!DeckCLRNative("../steam_api", s));
    assert(!DeckCLRNative("steam_api", "other"));
    assert(!DeckCLRNative("steam_api", "SteamAPI_../invalid"));
    assert(!DeckCLRNative("libSystem.Native", s));
    assert(!lookup);
    assert(!DeckCLRNative("steam_api", "SteamAPI_unknown") && lookup == 1);
    label = 1;
    assert(!DeckCLRNative("steam_api", s));
    label = 0;
    carried.libraries[1].path = "/root/other/libsteam_api.dylib";
    carried.count = 2;
    assert(!DeckCLRNative("steam_api", s) && lookup == 2);
    carried.count = 1;
    bool (*observe)(void) = (bool (*)(void))DeckCLRNative("steam_api", s);
    assert(observe && observe != running);
    assert(!observe() && errno == EAGAIN);
    available = YES;
    assert(observe() && errno == EAGAIN);
    assert(calls == 2 && reports == 2);
    pthread_t worker;
    assert(!pthread_create(&worker, NULL, checkWorker, (void *)observe));
    assert(!pthread_join(worker, NULL));
    assert(calls == 4 && reports == 4);
    puts("PASS: managed imports restricted to unique verified exports, original Steam client status and errno");
}
