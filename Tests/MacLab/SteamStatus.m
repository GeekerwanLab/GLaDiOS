// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include "GuestLink.h"
typedef struct {
    const GuestLinkSet *set;
    const GuestImage *image;
    const char *path;
} GuestBinder;
static GuestLinkSet sample;
static GuestImage entry, other;
static int calls, reports;
static int32_t answer;
static const char versions[] = "test";
static char message[32];

static int32_t client(const char *arg, char *buffer) {
    assert(arg == versions && buffer == message);
    strcpy(buffer, "client diagnostic");
    calls++;
    errno = ENOTCONN;
    return answer;
}
static bool booleanClient(void) {
    calls++;
    errno = EBUSY;
    return answer == 0;
}
static int32_t separate(const char *arg, char *buffer) {
    (void)arg; (void)buffer;
    return 42;
}
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t address) {
    assert(set == &sample);
    return address == (uintptr_t)client || address == (uintptr_t)separate || address == (uintptr_t)booleanClient ? &set->libraries[0] : NULL;
}
#include "DeckSteamStatus.inc"
@interface DeckMacLaunchObservation : NSObject <DeckLaunchObserver> @end
@implementation DeckMacLaunchObservation
+ (void)observeDesktopService:(int32_t)service result:(int32_t)result {
    assert(service == DeckServiceSteam && result == answer);
    reports++;
    errno = EIO;
}
@end
int main(void) {
    @autoreleasepool {
        const char *name = "_SteamInternal_SteamAPI_Init";
        const char *provider = "@rpath/libsteam_api.dylib";
        sample.executable_image = &entry;
        sample.count = 1;
        sample.libraries[0].path = "/test/libsteam_api.dylib";
        sample.libraries[0].install_name = (char *)provider;
        GuestBinder bind = {&sample, &entry, "/test/Game"};
        uint64_t exact = (uintptr_t)client;
        assert(DeckNativeService(&bind, 1, name, provider, 0) == 0);
        assert(DeckNativeService(&bind, 1, name, "other", exact) == exact);
        assert(DeckNativeService(&bind, 1, "_SteamAPI_Shutdown", provider, exact) == exact);
        assert(DeckNativeService(&bind, -2, name, provider, exact) == exact);
        bind.image = &other;
        assert(DeckNativeService(&bind, 1, name, provider, exact) == exact);
        bind.image = &entry;
        sample.libraries[0].path = "/test/other.dylib";
        assert(DeckNativeService(&bind, 1, name, provider, exact) == exact);
        sample.libraries[0].path = "/test/libsteam_api.dylib";
        DeckClientInit observed = (DeckClientInit)(uintptr_t)DeckNativeService(&bind, 1, name, provider, exact);
        assert(observed && observed != client);
        assert(DeckNativeService(&bind, 1, name, provider, (uintptr_t)separate) == (uintptr_t)separate);
        for (answer = -1; answer <= 4; answer++) {
            message[0] = 0;
            errno = 0;
            assert(observed(versions, message) == answer);
            assert(errno == ENOTCONN && !strcmp(message, "client diagnostic"));
        }
        assert(calls == 6 && reports == 6);
        void *raw = (void *)booleanClient;
        assert(DeckServiceSymbol(&sample, "SteamAPI_Init", NULL) == NULL);
        assert(DeckServiceSymbol(&sample, "SteamAPI_Unknown", raw) == raw);
        sample.libraries[0].path = "/test/another.bundle/Contents/MacOS/steam_api";
        assert(DeckServiceSymbol(&sample, "SteamAPI_Init", raw) == raw);
        sample.libraries[0].path = "/test/steam_api.bundle/Contents/MacOS/steam_api";
        DeckLegacyInit legacy = (DeckLegacyInit)DeckServiceSymbol(&sample, "SteamAPI_Init", raw);
        assert(legacy && legacy != booleanClient);
        answer = 1;
        assert(!legacy() && errno == EBUSY);
        answer = 0;
        assert(legacy() && errno == EBUSY);
        assert(calls == 8 && reports == 8);
        puts("PASS: native Steam status, exact provider, unmodified result, arguments, diagnostics and errno");
    }
}
