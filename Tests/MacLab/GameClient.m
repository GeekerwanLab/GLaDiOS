// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#import <Foundation/Foundation.h>
#include <assert.h>
#include "DeckGameClient.m"
#include "GuestLink.h"
typedef struct {
    const GuestLinkSet *set;
    const GuestImage *image;
    const char *path;
} GuestBinder;
#define GLADIOS_MAC_GAME_CLIENT 1
#include "DeckSteamStatus.inc"

// Resolve the native SDK imports through the production two-level binder.
// Only the loader's lookup of an address in a Mach-O mapping is synthetic.
static GuestLinkSet images;
static GuestImage mainImage, platform;
static GuestBinder callerImage;
static void desktop(void) { assert(false); }
const GuestLibrary *gl_library_at(const GuestLinkSet *set, uint64_t address) {
    return set == &images && address == (uintptr_t)desktop ? &images.libraries[0] : NULL;
}
static void *nativeImport(const char *name) {
    char symbol[128];
    int size = snprintf(symbol, sizeof symbol, "_%s", name);
    assert(size > 0 && size < (int)sizeof symbol);
    return (void *)(uintptr_t)DeckNativeService(&callerImage, 1, symbol, images.libraries[0].install_name,
                                                (uintptr_t)desktop);
}

// Local synthetic fixture. No account, game library, ticket or network I/O.
@interface FixtureSaves : NSObject <DeckGameSaves>
@property (copy) NSData *contents;
@property uint64_t active;
@property BOOL notified, denied;
@end
@implementation FixtureSaves
- (NSArray<NSNumber *> *)quota { return @[@20, @(20 - self.contents.length)]; }
- (int32_t)count { return self.contents ? 1 : 0; }
- (NSString *)name:(int32_t)index { return index == 0 && self.count ? @"GameSave_0.sav" : nil; }
- (NSData *)load:(NSString *)name { return [name isEqual:[self name:0]] ? self.contents : nil; }
- (int32_t)size:(NSString *)name { return [self load:name] ? (int32_t)self.contents.length : -1; }
- (int64_t)timestamp:(NSString *)name { return [self load:name] ? 123 : 0; }
- (BOOL)store:(NSString *)name data:(NSData *)data {
    if (![name isEqual:@"GameSave_0.sav"]) return NO;
    self.contents = data;
    return YES;
}
- (BOOL)remove:(NSString *)name {
    if (![self load:name]) return NO;
    self.contents = nil;
    return YES;
}
- (uint64_t)submit:(NSString *)name data:(NSData *)data {
    if (self.active || ![name isEqual:@"GameSave_0.sav"]) return 0;
    if (!self.denied) self.contents = data;
    self.notified = NO;
    self.active = self.denied ? 199 : 198;
    return self.active;
}
- (uint64_t)completedWrite {
    if (self.notified) return 0;
    self.notified = YES;
    return self.active;
}
- (int32_t)writeResult:(uint64_t)call consume:(BOOL)consume {
    if (!self.active || self.active != call) return -1;
    if (consume) self.active = 0;
    return self.denied ? 2 : 1;
}
- (void)flush {}
@end

@interface FixtureSession : NSObject <DeckGameSession>
@property uint32_t app, build;
@property uint64_t user, licenseOwner;
@property BOOL online;
@property (copy) NSString *sdk, *sdkDigest, *language, *persona, *ipCountry;
@property (copy) NSArray<NSNumber *> *installed, *subscribed, *storeIDs;
@property (copy) NSArray<NSString *> *storeNames;
@property (strong) id<DeckGameSaves> saves;
@property int32_t result;
@end
@implementation FixtureSession
- (BOOL)requestStats { return self.result != 0; }
- (int32_t)pollStats {
    int32_t code = self.result;
    self.result = 0;
    return code;
}
- (NSNumber *)stat:(NSString *)key kind:(int32_t)kind {
    return kind == 1 && [key isEqual:@"sample"] ? @42 : nil;
}
@end

static void checkSession(bool dave) {
    FixtureSession *f = [FixtureSession new];
    f.app = dave ? 1868140 : 3117820;
    f.build = dave ? 27054572 : 25901963;
    f.licenseOwner = 17;
    f.sdk = @"/test/game/libsteam_api.dylib";
    f.sdkDigest = @"test";
    f.language = @"english";
    f.persona = @"Test";
    f.ipCountry = @"JP";
    f.storeIDs = @[@41, @43];
    f.storeNames = @[@"A", @"试用"];
    f.installed = @[@41];
    f.subscribed = @[@41, @42];
    CFTypeRef session = (__bridge CFTypeRef)f;
    assert(!DeckBindGameClient(session));
    f.online = true;
    assert(!DeckBindGameClient(session));
    f.user = 13;
    assert(!DeckBindGameClient(session));
    f.licenseOwner = f.user;
    f.build++;
    assert(!DeckBindGameClient(session));
    f.build--;
    assert(DeckBindGameClient(session) && !DeckBindGameClient(session));
    NSDictionary *hashes = @{f.sdk: f.sdkDigest};
    assert(!connectClient() && !loggedOn(NULL) && !pipeHandle());
    assert(!DeckGameClientBegin(f.app + 1, hashes));
    assert(!DeckGameClientBegin(f.app, @{f.sdk: @"changed"}));
    assert(DeckGameClientBegin(f.app, hashes) && !DeckGameClientBegin(f.app, hashes));
    void *original = (void *)checkSession;
    assert(DeckGameResolve("/other/libsteam_api.dylib", "SteamAPI_Init", original) == original);
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_Init", NULL) == NULL);
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_Init", original) == connectClient);
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_ISteamClient_GetISteamApps", original) == getApps);
    assert(!DeckGameResolve(f.sdk.UTF8String, "SteamAPI_ISteamUser_GetAuthSessionTicket", original));
    assert(!needsLauncher(f.app) && needsLauncher(f.app + 1));
    assert(!create("SteamClient020") && !pipeHandle() && !userHandle());
    assert(connectClient() && ready() && running());
    int32_t p = pipeHandle(), u = userHandle();
    assert(p && u);
    void *c = create("SteamClient020");
    assert(c && !create("SteamClient021") && !create("SteamUser021"));
    void *player = getUser(c, u, p, dave ? "SteamUser021" : "SteamUser023");
    assert(player && loggedOn(player) && !getUser(c, u, p, dave ? "SteamUser023" : "SteamUser021"));
    assert(!getUser(c, 0, p, "SteamUser021") && !getUser(c, u, p, "SteamFriends017"));
    void *apps = getApps(c, u, p, "STEAMAPPS_INTERFACE_VERSION008");
    void *tools = utils(c, p, "SteamUtils010");
    assert(apps && tools && appID(tools) == f.app && !appID(player) && !owner(player));
    assert(steamID(player) == f.user && owner(apps) == f.user && !steamID(apps));
    assert(!strcmp(gameLanguage(apps), "english"));
    assert(!strcmp(ipCountry(tools), "JP") && !*ipCountry(apps));
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_ISteamUtils_GetIPCountry", original) == ipCountry);
    void *storage = getRemoteStorage(c, u, p, "STEAMREMOTESTORAGE_INTERFACE_VERSION016");
    assert(storage && !localChangeCount(storage) && !localChange(storage, 0, NULL, NULL));
    assert(!noTicket(player, NULL, 100));
    uint32_t actual = 9;
    char credentials[] = "private";
    assert(!noTicketBytes(player, credentials, sizeof credentials, &actual) && !actual && !strcmp(credentials, "private"));
    uint64_t total = 1, available = 1;
    assert(!quota(storage, &total, &available) && !total && !available);
    assert(!fileExists(storage, NULL) && !fileCount(storage) && !fileSize(player, "file"));
    FixtureSaves *saves = [FixtureSaves new];
    f.saves = saves;
    const char *slot = "GameSave_0.sav";
    assert(!quota(player, &total, &available) && !quota(storage, NULL, &available));
    assert(!fileWrite(storage, slot, NULL, 4) && !fileWrite(storage, slot, slot, -1));
    assert(!fileWrite(player, slot, "abcd", 4) && !fileWrite(storage, slot, slot, INT32_MAX));
    assert(fileWrite(storage, slot, "abcd", 4) == dave);
    if (dave) {
        assert(quota(storage, &total, &available) && total == 20 && available == 16);
        assert(fileCount(storage) == 1 && fileExists(storage, slot) && fileTime(storage, slot) == 123);
        int32_t bytes = -1;
        assert(!fileAt(storage, 1, &bytes) && !bytes && !fileAt(storage, 0, NULL));
        assert(!strcmp(fileAt(storage, 0, &bytes), slot) && bytes == 4 && fileSize(storage, slot) == 4);
        char copy[] = "xxxx";
        assert(!fileRead(storage, "other", copy, 4) && !fileRead(storage, slot, copy, -1));
        assert(fileRead(storage, slot, copy, 2) == 2 && !strcmp(copy, "abxx"));
        assert(fileRead(storage, slot, copy, 5) == 4 && !strcmp(copy, "abcd"));
        assert(fileDelete(storage, slot) && !fileDelete(storage, slot) && !fileCount(storage));
    } else {
        assert(!quota(storage, &total, &available) && !fileExists(storage, slot));
    }
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_ISteamRemoteStorage_GetLocalFileChangeCount", original) == localChangeCount);
    assert(owns(apps, f.app) && installed(apps, f.app) && !dlcInstalled(apps, f.app));
    assert(owns(apps, 41) && dlcInstalled(apps, 41) && owns(apps, 42) && !dlcInstalled(apps, 42));
    char title[10] = {};
    uint32_t offered = 0;
    bool published = false;
    assert(countDLC(apps) == 2 && !dlcInfo(apps, -1, &offered, &published, title, 10));
    assert(!dlcInfo(apps, 1, &offered, &published, title, 2));
    assert(dlcInfo(apps, 1, &offered, &published, title, 10));
    assert(offered == 43 && published && !strcmp(title, "试用") && !owns(apps, offered));
    assert(!owns(apps, 43) && !dlcInstalled(apps, 43));
    assert(!owns((void *)1, f.app) && !findUser(0, "SteamUser021"));
    assert(!findUser(u, "Unknown001"));
    startDispatch();
    Callback event;
    assert(!dequeue(0, &event) && dequeue(p, &event));
    assert(event.user == u && event.code == 101 && event.size == 1 && !dequeue(p, &event));
    releaseEvent(p);
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamAPI_ISteamRemoteStorage_FileWriteAsync", original) == fileWriteAsync);
    assert(!fileWriteAsync(storage, slot, NULL, 1) && !fileWriteAsync(storage, slot, "x", 0));
    assert(!fileWriteAsync(storage, slot, "x", UINT32_MAX) && !fileWriteAsync(tools, slot, "x", 1));
    assert(!fileWriteAsync(storage, "../slot", "x", 1));
    bool failed = false;
    assert(!callCompleted(tools, 0, &failed) && failed);
    if (dave) {
        for (int denied = 0; denied <= 1; ++denied) {
            saves.denied = denied;
            uint64_t handle = fileWriteAsync(storage, slot, "abcd", 4);
            assert(handle && !callCompleted(storage, handle, &failed) && failed);
            assert(callCompleted(tools, handle, &failed) && !failed);
            assert(dequeue(p, &event) && event.code == 703 && event.size == 16 && event.user == u);
            CallCompleted info;
            memcpy(&info, event.data, sizeof info);
            assert(info.call == handle && info.code == 1331 && info.size == 4);
            int32_t out = -1;
            assert(!result(0, handle, &out, 4, 1331, &failed) && failed);
            assert(!result(p, handle + 1, &out, 4, 1331, &failed) && failed);
            assert(!result(p, handle, &out, 4, 703, &failed) && failed);
            assert(!result(p, handle, &out, 1, 1331, &failed) && failed);
            assert(!result(p, handle, NULL, 4, 1331, &failed) && failed && out == -1);
            if (denied) assert(utilsResult(tools, handle, &out, 4, 1331, &failed));
            else assert(result(p, handle, &out, 4, 1331, &failed));
            assert(!failed && out == (denied ? 2 : 1));
            assert(!result(p, handle, &out, 4, 1331, &failed) && failed);
            releaseEvent(p);
            assert(!dequeue(p, &event));
        }
    } else {
        assert(!fileWriteAsync(storage, slot, "x", 1) && !dequeue(p, &event));
    }
    void *stats = getUserStats(c, u, p, "STEAMUSERSTATS_INTERFACE_VERSION012");
    f.result = 1;
    assert(requestStats(stats) && dequeue(p, &event) && event.code == 1101 && event.size == 20);
    uint64_t game, playerID;
    memcpy(&game, event.data, 8);
    memcpy(&playerID, event.data + 12, 8);
    assert(game == f.app && playerID == f.user && event.data[8] == 1);
    releaseEvent(p);
    int32_t value = 1;
    assert(!statInt(stats, "missing", &value) && value == 1 && statInt(stats, "sample", &value) && value == 42);
    assert(!changeInt(stats, "sample", 9) && !changeAchievement(stats, "sample"));
    f.online = false;
    dispatchFrame(p);
    assert(dequeue(p, &event) && event.code == 103 && event.size == 4);
    assert(!running() && !ready() && !loggedOn(player) && !connectClient());
    assert(!*ipCountry(tools));
    assert(!quota(storage, &total, &available) && !fileWrite(storage, slot, "abcd", 4));
    assert(!fileWriteAsync(storage, slot, "abcd", 4));
    assert(!steamID(player) && !subscribed(apps) && !dlcInstalled(apps, 41) && !owns(apps, f.app));
    shutdownClient();
    DeckGameClientEnd();
    assert(!DeckGameResolve(f.sdk.UTF8String, "SteamAPI_Init", original));
}

extern void checkControlABI(void *(*resolve)(const char *), uint64_t player, uint32_t app);
static int nativeEvents[3];
static void receive(ControlCallback *receiver, void *event) {
    assert(event);
    if (receiver->code == 101) nativeEvents[0]++;
    if (receiver->code == 1101) nativeEvents[1]++;
    if (receiver->code == 103) nativeEvents[2]++;
}
static int32_t eventSize(ControlCallback *receiver) {
    return receiver->code == 101 ? 1 : receiver->code == 1101 ? 20 : 4;
}
static void selectUser(void **cell) {
    *cell = controlFind(userHandle(), "SteamUser023");
}
static void checkNativeSession(void) {
    FixtureSession *f = [FixtureSession new];
    f.app = 870780;
    f.build = 21225456;
    f.sdk = @"/test/Game.app/Contents/MacOS/libsteam_api.dylib";
    f.sdkDigest = @"380eb50c2d0fabc5c7e448e89c34c029263769fd04f61136da30e4eae7c9f8d1";
    f.user = 17;
    f.language = @"english";
    f.licenseOwner = 25;
    NSString *caller = @"/test/Game.app/Contents/MacOS/platform.dylib";
    NSString *program = @"/test/Game.app/Contents/MacOS/Game";
    NSDictionary *hashes = @{
        f.sdk: f.sdkDigest,
        caller: @"7df6736ffc4a272c05608270fb74c50f34bada8018ac78322d6857174e4ef1da",
        program: @"e7b87774ca8cdf307777813b13a07385a2b35d3651ae32c4fa3188b8ff596459"
    };
    CFTypeRef ref = (__bridge CFTypeRef)f;
    assert(!DeckBindGameClient(ref));
    f.online = YES;
    f.build++;
    assert(!DeckBindGameClient(ref));
    f.build--;
    assert(DeckBindGameClient(ref));
    for (NSString *path in hashes) {
        NSMutableDictionary *other = [hashes mutableCopy];
        other[path] = @"different";
        assert(!DeckGameClientBegin(f.app, other));
    }
    assert(DeckGameClientBegin(f.app, hashes));
    assert(DeckLinkedGameClient(caller.UTF8String, f.sdk.UTF8String));
    assert(!DeckLinkedGameClient(program.UTF8String, f.sdk.UTF8String));
    assert(!DeckLinkedGameClient(caller.UTF8String, "/test/libsteam_api.dylib"));
    void *original = (void *)checkNativeSession;
    assert(DeckGameResolve(f.sdk.UTF8String, "SteamInternal_SteamAPI_Init", original) == controlConnect);
    assert(!DeckGameResolve(f.sdk.UTF8String, "SteamAPI_Init", original));
    assert(!DeckGameResolve(f.sdk.UTF8String, "SteamInternal_SteamAPI_Init", NULL));
    images.executable_image = &mainImage;
    images.count = 1;
    images.libraries[0].path = (char *)f.sdk.fileSystemRepresentation;
    images.libraries[0].install_name = "@rpath/libsteam_api.dylib";
    callerImage = (GuestBinder){&images, &platform, "/other/platform.dylib"};
    assert(nativeImport("SteamAPI_RunCallbacks") == desktop);
    callerImage.path = caller.fileSystemRepresentation;
    assert(nativeImport("SteamAPI_RunCallbacks") == controlDispatch);
    assert(nativeImport("SteamInternal_ContextInit") == controlContext);
    assert(nativeImport("SteamAPI_Shutdown") == controlShutdown);
    assert(nativeImport("SteamAPI_RestartAppIfNecessary") == needsLauncher);
    assert(nativeImport("SteamAPI_RegisterCallResult") == controlRegisterResult);
    assert(nativeImport("SteamAPI_UnregisterCallResult") == controlUnregisterResult);
    assert(nativeImport("SteamAPI_Unknown") == NULL);
    assert(DeckNativeService(&callerImage, -2, "_SteamAPI_RunCallbacks",
                             images.libraries[0].install_name, (uintptr_t)desktop) == (uintptr_t)desktop);
    assert(DeckNativeService(&callerImage, 1, "_SteamAPI_RunCallbacks",
                             "other", (uintptr_t)desktop) == (uintptr_t)desktop);
    assert(!controlFind(0, "SteamUser023"));
    const ControlCallbackMethods methods = {receive, NULL, eventSize};
    ControlCallback connected = {&methods, 0, 0}, stats = connected, disconnected = connected;
    controlRegister(&connected, 101);
    controlRegister(&connected, 101);
    controlRegister(&stats, 1101);
    controlRegister(&disconnected, 103);
    assert(!userHandle());
    f.result = 1;
    DeckClientInit init = (DeckClientInit)nativeImport("SteamInternal_SteamAPI_Init");
    assert(init && init == DeckObserveClientInit && init("SteamUser023\0", NULL) == 0);
    assert(!controlFind(0, "SteamUser023"));
    assert(controlFind(0, "SteamUtils010") && !controlFind(0, "SteamFriends018"));
    assert(!controlFind(-1, "SteamUtils010") && !controlFind(0, NULL));
    assert(!controlFind(userHandle(), "SteamUser021"));
    assert(!controlFind(userHandle(), "SteamClient020"));
    for (size_t i = 0; i < sizeof controlInterfaces / sizeof *controlInterfaces; ++i) {
        const ControlInterface *item = &controlInterfaces[i];
        assert(controlFind(userHandle(), item->version) == item);
        assert(controlInterface((void *)item, item->kind));
    }
    #define CHECK_METHODS(list) for (size_t n = 0; n < sizeof list / sizeof *list; ++n) assert(list[n])
    CHECK_METHODS(controlApps);
    CHECK_METHODS(controlUser);
    CHECK_METHODS(controlFriends);
    CHECK_METHODS(controlUtils);
    CHECK_METHODS(controlRemote);
    CHECK_METHODS(controlStats);
    #undef CHECK_METHODS
    ControlContext context = {selectUser, 0, NULL};
    void *player = *controlContext(&context);
    assert(player && steamID(player) == f.user && !subscribed(player));
    uint32_t length = 42;
    uint8_t untouched = 5;
    assert(!controlNoAuth(player, &untouched, 1, &length, NULL) && !length && untouched == 5);
    assert(controlNoSession(player, NULL, 0, f.user) && controlNoLicenseInfo(player, f.user, f.app));
    void *apps = controlFind(userHandle(), "STEAMAPPS_INTERFACE_VERSION008");
    assert(controlShared(apps) && owner(apps) == f.licenseOwner && owner(apps) != steamID(player));
    assert(*controlContext(&context) == player);
    checkControlABI(nativeImport, f.user, f.app);
    assert(nativeEvents[0] == 1 && nativeEvents[1] == 1 && nativeEvents[2] == 0);
    controlUnregister(&stats);
    void *counters = controlFind(userHandle(), "STEAMUSERSTATS_INTERFACE_VERSION013");
    int32_t sample = -1;
    assert(counters && !controlRequestStats(counters, f.licenseOwner));
    assert(!controlUserInt(counters, f.licenseOwner, "sample", &sample) && sample == -1);
    assert(controlUserInt(counters, f.user, "sample", &sample) && sample == 42);
    f.result = 2;
    uint64_t request = controlRequestStats(counters, f.user);
    assert(request);
    sample = -1;
    assert(!controlUserInt(counters, f.user, "sample", &sample) && sample == -1);
    controlRegisterResult(&stats, request);
    controlUnregisterResult(&stats, request);
    assert(!controlStatsReceiver);
    controlDispatch();
    assert(!(stats.flags & 1) && nativeEvents[1] == 1);
    assert(!controlUserInt(counters, f.user, "sample", &sample) && sample == -1);
    f.result = 1;
    assert(controlRequestStats(counters, f.user));
    assert(!controlUserInt(counters, f.user, "sample", &sample) && sample == -1);
    controlDispatch();
    assert(controlUserInt(counters, f.user, "sample", &sample) && sample == 42);
    f.online = false;
    controlDispatch();
    assert(nativeEvents[2] == 1 && !userHandle() && !steamID(player));
    assert(!controlShared(apps) && !owner(apps));
    assert(!*controlContext(&context) && controlConnect("SteamUser023\0", NULL) != 0);
    controlUnregister(&disconnected);
    controlUnregister(&connected);
    DeckGameClientEnd();
    assert(!DeckLinkedGameClient(caller.UTF8String, f.sdk.UTF8String));
    assert(nativeImport("SteamAPI_RunCallbacks") == desktop);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "control")) checkNativeSession();
        else checkSession(argc > 1 && !strcmp(argv[1], "dave"));
        puts("PASS: game client ABI, user and pipe scope, callback packing, read-only stats and revocation");
    }
    return 0;
}
