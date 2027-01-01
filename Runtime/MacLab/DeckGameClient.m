// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Steamworks bindings for the library client. No guest access to login,
// tickets or cloud writes. Local save names are checked by the host.
#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

@protocol DeckGameSaves <NSObject>
@property (readonly) int32_t count;
@property (readonly, copy) NSArray<NSNumber *> *quota;
- (NSString *)name:(int32_t)index;
- (int32_t)size:(NSString *)name;
- (int64_t)timestamp:(NSString *)name;
- (NSData *)load:(NSString *)name;
- (BOOL)store:(NSString *)name data:(NSData *)data;
- (BOOL)remove:(NSString *)name;
- (uint64_t)submit:(NSString *)name data:(NSData *)data;
- (uint64_t)completedWrite;
- (int32_t)writeResult:(uint64_t)call consume:(BOOL)consume;
- (void)flush;
@end

@protocol DeckGameSession <NSObject>
@property (readonly) uint32_t app, build;
@property (readonly) uint64_t user, licenseOwner;
@property (readonly) BOOL online;
@property (readonly, copy) NSString *sdk, *sdkDigest, *language, *persona, *ipCountry;
@property (readonly, copy) NSArray<NSNumber *> *installed, *subscribed, *storeIDs;
@property (readonly, copy) NSArray<NSString *> *storeNames;
@property (readonly) id<DeckGameSaves> saves;
- (BOOL)requestStats;
- (int32_t)pollStats;
- (NSNumber *)stat:(NSString *)key kind:(int32_t)kind;
@end

// A guest may leave worker threads alive after exit. Never rebind their handles.
static id<DeckGameSession> client;
static const char *language, *persona, *country;
static int32_t user, pipeID;
static _Atomic bool bound, initialized;
static _Atomic int32_t connectionEvent;

bool DeckBindGameClient(CFTypeRef ref) {
    id<DeckGameSession> candidate = (__bridge id<DeckGameSession>)ref;
    if (client || !candidate.online || !candidate.user || !candidate.licenseOwner ||
        (candidate.app != 870780 && candidate.user != candidate.licenseOwner) ||
        !((candidate.app == 870780 && candidate.build == 21225456) ||
          (candidate.app == 1868140 && candidate.build == 27054572) ||
          (candidate.app == 3117820 && candidate.build == 25901963)) ||
        !candidate.sdk.isAbsolutePath || !candidate.language.length ||
        candidate.storeIDs.count > 48 || candidate.storeIDs.count != candidate.storeNames.count) return false;
    language = strdup(candidate.language.UTF8String);
    persona = strdup(candidate.persona.UTF8String ?: "");
    country = strdup(candidate.ipCountry.UTF8String ?: "");
    if (!language || !persona || !country) return false;
    client = candidate;
    return true;
}

bool DeckGameClientBegin(uint32_t app, NSDictionary *hashes) {
    if (!client) return true;
    if (app != client.app || !client.online || ![hashes[client.sdk] isEqual:client.sdkDigest] || atomic_load(&bound)) return false;
    if (app == 870780) {
        NSString *dir = client.sdk.stringByDeletingLastPathComponent;
        if (![client.sdk hasSuffix:@"/Game.app/Contents/MacOS/libsteam_api.dylib"] ||
            ![hashes[[dir stringByAppendingPathComponent:@"platform.dylib"]] isEqual:@"7df6736ffc4a272c05608270fb74c50f34bada8018ac78322d6857174e4ef1da"] ||
            ![hashes[[dir stringByAppendingPathComponent:@"Game"]] isEqual:@"e7b87774ca8cdf307777813b13a07385a2b35d3651ae32c4fa3188b8ff596459"] ||
            ![client.sdkDigest isEqual:@"380eb50c2d0fabc5c7e448e89c34c029263769fd04f61136da30e4eae7c9f8d1"]) return false;
    }
    user = (int32_t)arc4random_uniform(INT32_MAX - 1) + 1;
    pipeID = (int32_t)arc4random_uniform(INT32_MAX - 1) + 1;
    atomic_store(&bound, true);
    return true;
}

void DeckGameClientEnd(void) {
    atomic_store(&bound, false);
    atomic_store(&initialized, false);
    [client.saves flush];
}

static bool running(void) { return atomic_load(&bound) && client.online; }
static bool ready(void) { return atomic_load(&initialized) && running(); }
static bool connectClient(void) {
    if (!running()) return false;
    if (!atomic_exchange(&initialized, true)) atomic_store(&connectionEvent, 101);
    return ready();
}

static void shutdownClient(void) {
    atomic_store(&initialized, false);
    atomic_store(&connectionEvent, 0);
    [client.saves flush];
}

static bool needsLauncher(uint32_t app) { return app != client.app || !running(); }
static int32_t userHandle(void) { return ready() ? user : 0; }
static int32_t pipeHandle(void) { return ready() ? pipeID : 0; }

// Opaque per-interface handles used only with the corresponding C exports.
typedef struct { const char *kind, *version; uint32_t app; } Interface;
static const Interface interfaces[] = {
    {"Client", "SteamClient020", 0},
    {"User", "SteamUser021", 1868140}, {"User", "SteamUser023", 3117820},
    {"Utils", "SteamUtils010", 0}, {"Friends", "SteamFriends017", 0},
    {"Apps", "STEAMAPPS_INTERFACE_VERSION008", 0}, {"AppList", "STEAMAPPLIST_INTERFACE_VERSION001", 0},
    {"UserStats", "STEAMUSERSTATS_INTERFACE_VERSION012", 0},
    {"UGC", "STEAMUGC_INTERFACE_VERSION016", 1868140}, {"UGC", "STEAMUGC_INTERFACE_VERSION017", 3117820},
    {"Controller", "SteamController008", 0}, {"Input", "SteamInput006", 0},
    {"HTMLSurface", "STEAMHTMLSURFACE_INTERFACE_VERSION_005", 0}, {"HTTP", "STEAMHTTP_INTERFACE_VERSION003", 0},
    {"Inventory", "STEAMINVENTORY_INTERFACE_V003", 0}, {"GameSearch", "SteamMatchGameSearch001", 0},
    {"Matchmaking", "SteamMatchMaking009", 0}, {"MatchmakingServers", "SteamMatchMakingServers002", 0},
    {"Networking", "SteamNetworking006", 0}, {"Parties", "SteamParties002", 0},
    {"GenericInterface", "SteamNetworkingMessages002", 0}, {"GenericInterface", "SteamNetworkingSockets012", 0},
    {"GenericInterface", "SteamNetworkingUtils004", 0}, {"Music", "STEAMMUSIC_INTERFACE_VERSION001", 0},
    {"MusicRemote", "STEAMMUSICREMOTE_INTERFACE_VERSION001", 0},
    {"ParentalSettings", "STEAMPARENTALSETTINGS_INTERFACE_VERSION001", 0},
    {"RemoteStorage", "STEAMREMOTESTORAGE_INTERFACE_VERSION016", 0},
    {"RemotePlay", "STEAMREMOTEPLAY_INTERFACE_VERSION001", 0},
    {"Screenshots", "STEAMSCREENSHOTS_INTERFACE_VERSION003", 0}, {"Video", "STEAMVIDEO_INTERFACE_V002", 0},
};
static void *lookup(const char *kind, const char *version) {
    if (!version || !ready()) return NULL;
    for (size_t i = 0; i < sizeof interfaces / sizeof *interfaces; i++) {
        const Interface *it = &interfaces[i];
        if ((!it->app || it->app == client.app) && (!kind || !strcmp(it->kind, kind)) &&
            !strcmp(it->version, version)) return (void *)it;
    }
    return NULL;
}
static bool controlInterface(void *ref, const char *kind);
static bool valid(void *ref, const char *kind) {
    if (!ref || !ready()) return false;
    if (client.app == 870780) return controlInterface(ref, kind);
    for (size_t i = 0; i < sizeof interfaces / sizeof *interfaces; i++) {
        const Interface *it = &interfaces[i];
        if (ref == it) return (!it->app || it->app == client.app) && !strcmp(it->kind, kind);
    }
    return false;
}

static void *create(const char *version) { return lookup("Client", version); }
static void *findUser(int32_t u, const char *version) { return u == user ? lookup(NULL, version) : NULL; }
static void *utils(void *ref, int32_t p, const char *version) {
    return valid(ref, "Client") && p == pipeID ? lookup("Utils", version) : NULL;
}
#define CLIENT_INTERFACES(X) \
    X(AppList) X(Apps) X(Controller) X(Friends) X(GameSearch) X(GenericInterface) X(HTMLSurface) X(HTTP) \
    X(Input) X(Inventory) X(Matchmaking) X(MatchmakingServers) X(Music) X(MusicRemote) X(Networking) \
    X(ParentalSettings) X(Parties) X(RemotePlay) X(RemoteStorage) X(Screenshots) X(UGC) X(User) X(UserStats) X(Video)
#define GETTER(kind) \
    static void *get##kind(void *ref, int32_t u, int32_t p, const char *version) { \
        return valid(ref, "Client") && u == user && p == pipeID ? lookup(#kind, version) : NULL; \
    }
CLIENT_INTERFACES(GETTER)
#undef GETTER

static uint64_t steamID(void *ref) { return valid(ref, "User") ? client.user : 0; }
static int32_t currentUser(void *ref) { return valid(ref, "User") ? user : 0; }
static bool loggedOn(void *ref) { return valid(ref, "User"); }
static uint32_t appID(void *ref) { return valid(ref, "Utils") ? client.app : 0; }
static uint64_t owner(void *ref) { return valid(ref, "Apps") ? client.licenseOwner : 0; }
static int32_t build(void *ref) { return valid(ref, "Apps") ? (int32_t)client.build : 0; }
static const char *gameLanguage(void *ref) { return valid(ref, "Apps") ? language : ""; }
static const char *playerName(void *ref) { return valid(ref, "Friends") ? persona : ""; }
static bool subscribed(void *ref) { return valid(ref, "Apps"); }
static bool owns(void *ref, uint32_t id) {
    return valid(ref, "Apps") && (id == client.app || [client.subscribed containsObject:@(id)]);
}
static bool dlcInstalled(void *ref, uint32_t id) {
    return valid(ref, "Apps") && id != client.app && [client.installed containsObject:@(id)];
}
static bool installed(void *ref, uint32_t id) {
    return valid(ref, "Apps") && (id == client.app || dlcInstalled(ref, id));
}
static int32_t countDLC(void *ref) {
    return valid(ref, "Apps") ? (int32_t)client.storeIDs.count : 0;
}
static bool dlcInfo(void *ref, int32_t index, uint32_t *id, bool *available, char *name, int32_t capacity) {
    if (index < 0 || index >= countDLC(ref) || !id || !available || !name || capacity < 1) return false;
    if (![client.storeNames[index] getCString:name maxLength:(NSUInteger)capacity encoding:NSUTF8StringEncoding])
        return false;
    *id = client.storeIDs[index].unsignedIntValue;
    *available = true; // Only entries from the live public catalog are enumerable.
    return true;
}

// Steamworks.NET drains callbacks from the current pipe. Never enqueue
// success events for unsupported queries, stats or achievement operations.
typedef struct { int32_t user, code; uint8_t *data; int32_t size; } Callback;
enum { kCallCompleted = 703, kFileWriteComplete = 1331 };
typedef struct { uint64_t call; int32_t code; uint32_t size; } CallCompleted;
_Static_assert(sizeof(CallCompleted) == 16, "SteamAPICallCompleted_t layout");
static _Thread_local uint8_t payload[32] __attribute__((aligned(16)));
static _Thread_local bool outstanding;
static void startDispatch(void) { outstanding = false; }
static void dispatchFrame(int32_t p) {
    if (p == pipeID && !running() && atomic_exchange(&initialized, false))
        atomic_store(&connectionEvent, 103);
}
static bool dequeue(int32_t p, Callback *out) {
    if (!atomic_load(&bound) || p != pipeID || outstanding || !out) return false;
    int32_t code = atomic_exchange(&connectionEvent, 0);
    if (code == 101 && !ready()) return false;
    int32_t statResult = code == 0 && ready() ? [client pollStats] : 0;
    if (statResult) code = 1101;
    uint64_t write = code == 0 && ready() && client.app == 1868140 ? [client.saves completedWrite] : 0;
    if (write) code = kCallCompleted;
    if (!code) return false;
    memset(payload, 0, sizeof payload);
    int32_t size = 1;
    if (code == kCallCompleted) {
        // This event only advertises a completed operation. Retrieve the
        // actual RemoteStorageFileWriteAsyncComplete_t by its call handle.
        CallCompleted done = { write, kFileWriteComplete, sizeof(int32_t) };
        memcpy(payload, &done, sizeof done);
        size = sizeof done;
    } else if (code == 1101) {
        // UserStatsReceived_t is packed to four bytes on Darwin.
        uint64_t game = client.app, player = client.user;
        memcpy(payload, &game, 8);
        memcpy(payload + 8, &statResult, 4);
        memcpy(payload + 12, &player, 8);
        size = 20;
    } else if (code == 103) {
        int32_t reason = 3; // k_EResultNoConnection
        memcpy(payload, &reason, sizeof reason);
        size = sizeof reason;
    }
    out->user = user;
    out->code = code;
    out->data = payload;
    out->size = size;
    outstanding = true;
    return true;
}
static void releaseEvent(int32_t p) { if (p == pipeID) outstanding = false; }
static bool result(int32_t p, uint64_t call, void *out, int32_t length, int32_t expected, bool *failed) {
    if (failed) *failed = true;
    if (!ready() || p != pipeID || !call || !out || length != sizeof(int32_t) ||
        expected != kFileWriteComplete || client.app != 1868140) return false;
    int32_t code = [client.saves writeResult:call consume:YES];
    if (code <= 0) return false;
    memcpy(out, &code, sizeof code);
    if (failed) *failed = false;
    return true;
}
static bool utilsResult(void *ref, uint64_t call, void *out, int32_t length, int32_t expected, bool *failed) {
    return result(valid(ref, "Utils") ? pipeID : 0, call, out, length, expected, failed);
}
static bool callCompleted(void *ref, uint64_t call, bool *failed) {
    int32_t code = valid(ref, "Utils") && client.app == 1868140 && call && client.saves
        ? [client.saves writeResult:call consume:NO] : -1;
    if (failed) *failed = code < 0;
    return code > 0;
}
static void warning(__unused void *ref, __unused void (*callback)(int32_t, const char *)) {}
static bool unavailable(__unused void *ref) { return false; }
// This client has no ticket service. Return the SDK's invalid call handle.
// Neither read the game's payload nor produce credentials.
static uint64_t noTicket(__unused void *ref, __unused void *data, __unused int32_t size) { return 0; }
static bool noTicketBytes(__unused void *ref, __unused void *buffer, __unused int32_t size, uint32_t *actual) {
    if (actual) *actual = 0;
    return false;
}
static const char *ipCountry(void *ref) { return valid(ref, "Utils") ? country : ""; }
// The launcher completes sync before starting. There is no in-game
// Dynamic Cloud Sync queue, including when the device wakes from sleep.
static int32_t localChangeCount(__unused void *ref) { return 0; }
static const char *localChange(__unused void *ref, __unused int32_t index, int32_t *change, int32_t *path) {
    if (change) *change = 0;
    if (path) *path = 0;
    return NULL;
}

static id<DeckGameSaves> storage(void *ref) {
    return valid(ref, "RemoteStorage") && client.app == 1868140 ? client.saves : nil;
}
static NSString *saveName(const char *path) {
    if (!path || strnlen(path, 161) > 160) return nil;
    return [NSString stringWithUTF8String:path];
}
static bool quota(void *ref, uint64_t *total, uint64_t *available) {
    if (!total || !available) return false;
    *total = *available = 0;
    NSArray<NSNumber *> *values = storage(ref).quota;
    if (values.count != 2) return false;
    *total = values[0].unsignedLongLongValue;
    *available = values[1].unsignedLongLongValue;
    return true;
}
static int32_t fileCount(void *ref) { return storage(ref).count; }
static const char *fileAt(void *ref, int32_t index, int32_t *size) {
    static _Thread_local char slot[161];
    if (!size) return NULL;
    *size = 0;
    id<DeckGameSaves> saves = storage(ref);
    NSString *name = [saves name:index];
    if (!name || ![name getCString:slot maxLength:sizeof slot encoding:NSUTF8StringEncoding]) return NULL;
    int32_t length = [saves size:name];
    if (length < 0) return NULL;
    *size = length;
    return slot;
}
static int32_t saveSize(void *ref, const char *path) {
    id<DeckGameSaves> saves = storage(ref);
    NSString *name = saveName(path);
    return saves && name ? [saves size:name] : -1;
}
static bool fileExists(void *ref, const char *path) { return saveSize(ref, path) >= 0; }
static int32_t fileSize(void *ref, const char *path) { return MAX(0, saveSize(ref, path)); }
static int64_t fileTime(void *ref, const char *path) {
    NSString *name = saveName(path);
    return name ? [storage(ref) timestamp:name] : 0;
}
static int32_t fileRead(void *ref, const char *path, void *buffer, int32_t capacity) {
    if (!buffer || capacity <= 0) return 0;
    @autoreleasepool {
        NSString *name = saveName(path);
        NSData *data = name ? [storage(ref) load:name] : nil;
        if (!data.length) return 0;
        size_t length = MIN(data.length, (NSUInteger)capacity);
        memcpy(buffer, data.bytes, length);
        return (int32_t)length;
    }
}
static bool fileWrite(void *ref, const char *path, const void *buffer, int32_t length) {
    if (!buffer || length <= 0 || length > 100 * 1024 * 1024) return false;
    @autoreleasepool {
        id<DeckGameSaves> saves = storage(ref);
        NSString *name = saveName(path);
        if (!saves || !name) return false;
        bool ok = [saves store:name data:[NSData dataWithBytes:buffer length:(NSUInteger)length]];
        if (!ok) fprintf(stderr, "[mac] local save write failed\n");
        return ok;
    }
}
static uint64_t fileWriteAsync(void *ref, const char *path, const void *buffer, uint32_t length) {
    if (!buffer || length == 0 || length > 100 * 1024 * 1024) return 0;
    @autoreleasepool {
        id<DeckGameSaves> saves = storage(ref);
        NSString *name = saveName(path);
        if (!saves || !name) return 0;
        return [saves submit:name data:[NSData dataWithBytes:buffer length:length]];
    }
}
static bool fileDelete(void *ref, const char *path) {
    NSString *name = saveName(path);
    return name && [storage(ref) remove:name];
}
static bool noCloudFile(__unused void *ref, __unused const char *path) { return false; }
static int32_t syncPlatforms(__unused void *ref, __unused const char *path) { return 0; }
static bool noSync(__unused void *ref, __unused const char *path, __unused int32_t platforms) { return false; }
static bool requestStats(void *ref) { return valid(ref, "UserStats") && [client requestStats]; }
static NSNumber *statValue(void *ref, const char *key, int32_t kind) {
    if (!valid(ref, "UserStats") || !key || strnlen(key, 256) >= 256) return nil;
    NSString *name = [NSString stringWithUTF8String:key];
    return name.length ? [client stat:name kind:kind] : nil;
}
static bool statInt(void *ref, const char *key, int32_t *out) {
    NSNumber *value = statValue(ref, key, 1);
    if (!value || !out) return false;
    *out = value.intValue;
    return true;
}
static bool statFloat(void *ref, const char *key, float *out) {
    NSNumber *value = statValue(ref, key, 2);
    if (!value || !out) return false;
    *out = value.floatValue;
    return true;
}
static bool achievement(void *ref, const char *key, bool *out) {
    NSNumber *value = statValue(ref, key, 4);
    if (!value || !out) return false;
    *out = value.boolValue;
    return true;
}
static bool changeAchievement(__unused void *ref, __unused const char *key) { return false; }
static bool changeInt(__unused void *ref, __unused const char *key, __unused int32_t value) { return false; }
static bool changeFloat(__unused void *ref, __unused const char *key, __unused float value) { return false; }
static bool presence(__unused void *ref, __unused const char *key, __unused const char *value) { return false; }
static uint64_t query(__unused void *ref, __unused uint32_t account, __unused int32_t list, __unused int32_t kind, __unused int32_t order,
                      __unused uint32_t creator, __unused uint32_t consumer, __unused uint32_t page) { return UINT64_MAX; }
static uint64_t sendQuery(__unused void *ref, __unused uint64_t queryID) { return 0; }
static bool releaseQuery(__unused void *ref, __unused uint64_t queryID) { return false; }

#include "DeckControlClient.inc"

void *DeckGameResolve(const char *path, const char *name, void *original) {
    if (!original || !name || !path || !client || strcmp(path, client.sdk.fileSystemRepresentation)) return original;
    if (!atomic_load(&bound)) return NULL;
    if (client.app == 870780) return controlService(name);
#define ENTRY(symbol, impl) if (!strcmp(name, #symbol)) return (void *)impl
    ENTRY(SteamAPI_IsSteamRunning, running);
    ENTRY(SteamAPI_RestartAppIfNecessary, needsLauncher);
    ENTRY(SteamAPI_Init, connectClient);
    ENTRY(SteamAPI_Shutdown, shutdownClient);
    ENTRY(SteamAPI_GetHSteamPipe, pipeHandle);
    ENTRY(SteamAPI_GetHSteamUser, userHandle);
    ENTRY(SteamInternal_CreateInterface, create);
    ENTRY(SteamInternal_FindOrCreateUserInterface, findUser);
    ENTRY(SteamAPI_ISteamClient_GetISteamUtils, utils);
#define EXPORT(kind) ENTRY(SteamAPI_ISteamClient_GetISteam##kind, get##kind);
    CLIENT_INTERFACES(EXPORT)
#undef EXPORT
    ENTRY(SteamAPI_ISteamClient_SetWarningMessageHook, warning);
    ENTRY(SteamAPI_ISteamUtils_SetWarningMessageHook, warning);
    ENTRY(SteamAPI_ISteamUser_GetSteamID, steamID);
    ENTRY(SteamAPI_ISteamUser_GetHSteamUser, currentUser);
    ENTRY(SteamAPI_ISteamUser_BLoggedOn, loggedOn);
    ENTRY(SteamAPI_ISteamUser_RequestEncryptedAppTicket, noTicket);
    ENTRY(SteamAPI_ISteamUser_GetEncryptedAppTicket, noTicketBytes);
    ENTRY(SteamAPI_ISteamUtils_GetAppID, appID);
    ENTRY(SteamAPI_ISteamUtils_GetIPCountry, ipCountry);
    ENTRY(SteamAPI_ISteamUtils_IsAPICallCompleted, callCompleted);
    ENTRY(SteamAPI_ISteamUtils_GetAPICallResult, utilsResult);
    ENTRY(SteamAPI_ISteamUtils_IsOverlayEnabled, unavailable);
    ENTRY(SteamAPI_ISteamUtils_IsSteamRunningOnSteamDeck, unavailable);
    ENTRY(SteamAPI_ISteamUtils_IsSteamInBigPictureMode, unavailable);
    ENTRY(SteamAPI_ISteamUtils_IsSteamRunningInVR, unavailable);
    ENTRY(SteamAPI_ISteamFriends_GetPersonaName, playerName);
    ENTRY(SteamAPI_ISteamFriends_SetRichPresence, presence);
    ENTRY(SteamAPI_ISteamApps_BIsSubscribed, subscribed);
    ENTRY(SteamAPI_ISteamApps_BIsSubscribedApp, owns);
    ENTRY(SteamAPI_ISteamApps_BIsDlcInstalled, dlcInstalled);
    ENTRY(SteamAPI_ISteamApps_BIsAppInstalled, installed);
    ENTRY(SteamAPI_ISteamApps_GetCurrentGameLanguage, gameLanguage);
    ENTRY(SteamAPI_ISteamApps_GetAppOwner, owner);
    ENTRY(SteamAPI_ISteamApps_GetAppBuildId, build);
    ENTRY(SteamAPI_ISteamApps_GetDLCCount, countDLC);
    ENTRY(SteamAPI_ISteamApps_BGetDLCDataByIndex, dlcInfo);
    ENTRY(SteamAPI_ISteamUserStats_RequestCurrentStats, requestStats);
    ENTRY(SteamAPI_ISteamUserStats_GetStatInt32, statInt);
    ENTRY(SteamAPI_ISteamUserStats_GetStatFloat, statFloat);
    ENTRY(SteamAPI_ISteamUserStats_SetStatInt32, changeInt);
    ENTRY(SteamAPI_ISteamUserStats_SetStatFloat, changeFloat);
    ENTRY(SteamAPI_ISteamUserStats_GetAchievement, achievement);
    ENTRY(SteamAPI_ISteamUserStats_SetAchievement, changeAchievement);
    ENTRY(SteamAPI_ISteamUserStats_ClearAchievement, changeAchievement);
    ENTRY(SteamAPI_ISteamUserStats_StoreStats, unavailable);
    ENTRY(SteamAPI_ISteamRemoteStorage_IsCloudEnabledForAccount, unavailable);
    ENTRY(SteamAPI_ISteamRemoteStorage_IsCloudEnabledForApp, unavailable);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetLocalFileChangeCount, localChangeCount);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetLocalFileChange, localChange);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetQuota, quota);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetFileCount, fileCount);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetFileNameAndSize, fileAt);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetFileTimestamp, fileTime);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetFileSize, fileSize);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileExists, fileExists);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileRead, fileRead);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileWrite, fileWrite);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileWriteAsync, fileWriteAsync);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileDelete, fileDelete);
    ENTRY(SteamAPI_ISteamRemoteStorage_FileForget, noCloudFile);
    ENTRY(SteamAPI_ISteamRemoteStorage_FilePersisted, noCloudFile);
    ENTRY(SteamAPI_ISteamRemoteStorage_GetSyncPlatforms, syncPlatforms);
    ENTRY(SteamAPI_ISteamRemoteStorage_SetSyncPlatforms, noSync);
    ENTRY(SteamAPI_ISteamRemoteStorage_BeginFileWriteBatch, unavailable);
    ENTRY(SteamAPI_ISteamRemoteStorage_EndFileWriteBatch, unavailable);
    ENTRY(SteamAPI_ISteamUGC_CreateQueryUserUGCRequest, query);
    ENTRY(SteamAPI_ISteamUGC_SendQueryUGCRequest, sendQuery);
    ENTRY(SteamAPI_ISteamUGC_ReleaseQueryUGCRequest, releaseQuery);
    ENTRY(SteamAPI_ManualDispatch_Init, startDispatch);
    ENTRY(SteamAPI_ManualDispatch_RunFrame, dispatchFrame);
    ENTRY(SteamAPI_ManualDispatch_GetNextCallback, dequeue);
    ENTRY(SteamAPI_ManualDispatch_FreeLastCallback, releaseEvent);
    ENTRY(SteamAPI_ManualDispatch_GetAPICallResult, result);
#undef ENTRY
    // Never forward a host interface handle to the unrelated desktop ABI.
    if (strnlen(name, 129) <= 128 && strspn(name, "0123456789_abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ") == strlen(name))
        fprintf(stderr, "[mac] unsupported Steam method %s\n", name);
    return NULL;
}
