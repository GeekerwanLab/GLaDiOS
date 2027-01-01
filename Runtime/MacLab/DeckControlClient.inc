// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

// Control uses the arm64 Darwin C++ client ABI from platform.dylib. This
// adapter is available only during the existing authenticated single-player
// session, after validating the executable, caller and SDK together.
bool DeckLinkedGameClient(const char *path, const char *provider) {
    if (!path || !provider || !atomic_load(&bound) || client.app != 870780 ||
        strcmp(provider, client.sdk.fileSystemRepresentation)) return false;
    NSString *dir = client.sdk.stringByDeletingLastPathComponent;
    return !strcmp(path, [dir stringByAppendingPathComponent:@"platform.dylib"].fileSystemRepresentation);
}

typedef struct {
    void *const *methods;
    const char *kind;
    const char *version;
} ControlInterface;

// On Darwin arm64 unsupported scalar and pointer operations return zero
// in x0. A void caller ignores it. Use explicit failures for enums where
// zero means success. No guest call can initiate another user's session.
static uintptr_t controlDecline(__unused void *self) { return 0; }
static int32_t controlNoVoice(__unused void *self) { return 1; }
static uint32_t controlNoAuth(__unused void *self, __unused void *output, __unused int32_t size,
                              uint32_t *actual, __unused const void *identity) {
    if (actual) *actual = 0;
    return 0;
}
static int32_t controlNoSession(__unused void *self, __unused const void *data, __unused int32_t size,
                                __unused uint64_t id) { return 1; }
static int32_t controlNoLicenseInfo(__unused void *self, __unused uint64_t id, __unused uint32_t app) { return 2; }
static int32_t controlUniverse(void *self) { return valid(self, "Utils") ? 1 : 0; }
static int32_t controlFailure(__unused void *self) { return 2; }
static const char *controlEmpty(__unused void *self) { return ""; }
static bool controlShared(void *self) { return valid(self, "Apps") && client.user != client.licenseOwner; }
static const char *controlUILanguage(void *self) { return valid(self, "Utils") ? language : ""; }
static const char *controlAccount(void *self, uint64_t id) {
    return valid(self, "Friends") && id == client.user ? playerName(self) : "";
}

// Northlight asks for the playing user's counters, including on a borrowed
// copy. Never send another account's ID to Steam or read the lender's data.
typedef struct ControlCallback ControlCallback;
static ControlCallback *controlStatsReceiver;
static uint64_t controlPendingStats;
static uint32_t controlSerial;
static _Atomic bool controlReceivedStats;
static uint64_t controlRequestStats(void *self, uint64_t id) {
    if (!valid(self, "UserStats") || id != client.user) return 0;
    @synchronized (client) {
        if (!ready()) return 0;
        if (controlPendingStats) return controlPendingStats;
        if (!requestStats(self)) return 0;
        // A refresh can replace the previous snapshot before its callback.
        // Hold reads until this request completes, including on retries.
        atomic_store(&controlReceivedStats, false);
        controlPendingStats = ((uint64_t)(uint32_t)pipeID << 32) | ++controlSerial;
        return controlPendingStats;
    }
}
static bool controlUserInt(void *self, uint64_t id, const char *key, int32_t *out) {
    return atomic_load(&controlReceivedStats) && id == client.user && statInt(self, key, out);
}
static bool controlUserFloat(void *self, uint64_t id, const char *key, float *out) {
    return atomic_load(&controlReceivedStats) && id == client.user && statFloat(self, key, out);
}
static bool controlUserAchievement(void *self, uint64_t id, const char *key, bool *out) {
    return atomic_load(&controlReceivedStats) && id == client.user && achievement(self, key, out);
}

// Slot numbers refer to the indicated versions, not the string order of
// the SDK's exported flat functions. Never expose an IL2CPP opaque handle
// to a caller that expects a C++ object.
static void *const controlApps[32] = {
    [0] = subscribed, [1] = unavailable, [2] = unavailable, [3] = unavailable,
    [4] = gameLanguage, [5] = gameLanguage, [6] = owns, [7] = dlcInstalled,
    [8] = controlDecline, [9] = unavailable, [10] = countDLC, [11] = dlcInfo,
    [12 ... 18] = controlDecline, [19] = installed, [20] = owner, [21] = controlEmpty,
    [22] = controlDecline, [23] = build, [24 ... 26] = controlDecline, [27] = controlShared,
    [28 ... 31] = controlDecline
};
static void *const controlUser[36] = {
    [0] = currentUser, [1] = loggedOn, [2] = steamID, [3 ... 8] = controlDecline,
    [9 ... 11] = controlNoVoice, [12] = controlDecline, [13] = controlNoAuth,
    [14] = controlDecline, [15] = controlNoSession, [16 ... 17] = controlDecline,
    [18] = controlNoLicenseInfo, [19 ... 20] = controlDecline, [21] = noTicket,
    [22] = noTicketBytes, [23 ... 35] = controlDecline
};
static void *const controlFriends[86] = {
    [0] = playerName, [1 ... 6] = controlDecline, [7] = controlAccount,
    [8] = controlDecline, [9] = controlEmpty, [10] = controlDecline, [11] = controlEmpty,
    [12 ... 85] = controlDecline
};
static void *const controlUtils[42] = {
    [0 ... 1] = controlDecline, [2] = controlUniverse, [3] = controlDecline,
    [4] = ipCountry, [5 ... 8] = controlDecline, [9] = appID, [10] = controlDecline,
    [11] = callCompleted, [12] = controlFailure, [13] = utilsResult, [14 ... 15] = controlDecline,
    [16] = warning, [17] = unavailable, [18] = unavailable, [19 ... 22] = controlDecline,
    [23] = controlUILanguage, [24 ... 41] = controlDecline
};
static void *const controlRemote[62] = {
    [0 ... 12] = controlDecline, [13] = noCloudFile, [14] = noCloudFile,
    [15 ... 16] = controlDecline, [17] = syncPlatforms, [18] = fileCount,
    [19] = fileAt, [20] = quota, [21] = unavailable, [22] = unavailable,
    [23 ... 54] = controlDecline, [55] = localChangeCount, [56] = localChange,
    [57 ... 61] = controlDecline
};
static void *const controlStats[49] = {
    [0] = statInt, [1] = statFloat, [2] = changeInt, [3] = changeFloat,
    [4] = controlDecline, [5] = achievement, [6] = changeAchievement, [7] = changeAchievement,
    [8] = controlDecline, [9] = unavailable, [10] = controlDecline, [11] = controlEmpty,
    [12 ... 13] = controlDecline, [14] = controlEmpty, [15] = controlRequestStats,
    [16] = controlUserInt, [17] = controlUserFloat, [18] = controlUserAchievement,
    [19 ... 22] = controlDecline,
    [23] = controlEmpty, [24 ... 48] = controlDecline
};
static const ControlInterface controlInterfaces[] = {
    {controlUser, "User", "SteamUser023"},
    {controlApps, "Apps", "STEAMAPPS_INTERFACE_VERSION008"},
    {controlUtils, "Utils", "SteamUtils010"},
    {controlFriends, "Friends", "SteamFriends018"},
    {controlRemote, "RemoteStorage", "STEAMREMOTESTORAGE_INTERFACE_VERSION016"},
    {controlStats, "UserStats", "STEAMUSERSTATS_INTERFACE_VERSION013"}
};

static bool controlInterface(void *ref, const char *kind) {
    for (size_t i = 0; i < sizeof controlInterfaces / sizeof *controlInterfaces; i++) {
        const ControlInterface *item = &controlInterfaces[i];
        if (ref == item) return !strcmp(item->kind, kind);
    }
    return false;
}

static void *controlFind(int32_t handle, const char *version) {
    if (!ready() || !version) return NULL;
    // ISteamUtils is scoped to the pipe. Its SDK accessor passes no user.
    if (handle != user && !(handle == 0 && !strcmp(version, "SteamUtils010"))) return NULL;
    for (size_t i = 0; i < sizeof controlInterfaces / sizeof *controlInterfaces; i++) {
        const ControlInterface *item = &controlInterfaces[i];
        if (!strcmp(item->version, version)) return (void *)item;
    }
    return NULL;
}

// SDK accessors have one mutable cell per interface. Init receives the
// address of the cell and selects a version through the live user handle.
typedef struct {
    void (*init)(void **);
    uintptr_t generation;
    void *value;
} ControlContext;
static void **controlContext(ControlContext *ctx) {
    if (!ctx || !ctx->init) return NULL;
    @synchronized (client) {
        uintptr_t current = ready() ? (uintptr_t)pipeID : 0;
        if (ctx->generation != current) {
            ctx->value = NULL;
            if (current) ctx->init(&ctx->value);
            ctx->generation = current;
        }
        return &ctx->value;
    }
}

static int32_t controlConnect(const char *versions, char *diagnostic) {
    if (!versions || !running()) return 2;
    if (!connectClient()) return 1;
    if (diagnostic) diagnostic[0] = 0;
    return 0;
}

typedef struct {
    void (*run)(ControlCallback *, void *);
    void (*result)(ControlCallback *, void *, bool, uint64_t);
    int32_t (*size)(ControlCallback *);
} ControlCallbackMethods;
struct ControlCallback {
    const ControlCallbackMethods *methods;
    uint8_t flags;
    int32_t code;
};
static ControlCallback *controlListeners[32];

static void controlRegisterResult(ControlCallback *cb, uint64_t call) {
    if (!cb || !call) return;
    @synchronized (client) {
        if (ready() && call == controlPendingStats && cb->code == 1101 &&
            !(cb->flags & 2) && !controlStatsReceiver) controlStatsReceiver = cb;
    }
}
static void controlUnregisterResult(ControlCallback *cb, uint64_t call) {
    @synchronized (client) {
        if (call == controlPendingStats && cb == controlStatsReceiver) controlStatsReceiver = NULL;
    }
}
static void controlClearStats(void) {
    controlStatsReceiver = NULL;
    controlPendingStats = 0;
    atomic_store(&controlReceivedStats, false);
}
static void controlShutdown(void) {
    @synchronized (client) {
        controlClearStats();
        shutdownClient();
    }
}
// Called under the dispatch lock. Complete the tracked call before
// broadcasting UserStatsReceived_t. A callback can re-enter this client.
static void controlStatsReady(const Callback *event) {
    if (event->code == 103) { controlClearStats(); return; }
    if (event->code != 1101 || event->size != 20 || !controlPendingStats) return;
    int32_t result;
    memcpy(&result, (const uint8_t *)event->data + 8, sizeof result);
    uint64_t call = controlPendingStats;
    ControlCallback *cb = controlStatsReceiver;
    controlClearStats();
    atomic_store(&controlReceivedStats, result == 1 && ready());
    if (cb && cb->methods && cb->methods->result && cb->methods->size &&
        cb->methods->size(cb) == event->size)
        cb->methods->result(cb, event->data, result != 1, call);
}

static void controlRegister(ControlCallback *receiver, int32_t code) {
    if (!receiver || !atomic_load(&bound) ||
        (code != 101 && code != 103 && code != 1101)) return;
    @synchronized (client) {
        if ((receiver->flags & 2) || !atomic_load(&bound)) return;
        for (size_t i = 0; i < sizeof controlListeners / sizeof *controlListeners; ++i) {
            if (controlListeners[i] == receiver) return;
        }
        for (size_t i = 0; i < sizeof controlListeners / sizeof *controlListeners; ++i) {
            if (controlListeners[i]) continue;
            receiver->code = code;
            receiver->flags |= 1;
            controlListeners[i] = receiver;
            return;
        }
    }
}
static void controlUnregister(ControlCallback *receiver) {
    if (!receiver) return;
    @synchronized (client) {
        for (size_t i = 0; i < sizeof controlListeners / sizeof *controlListeners; ++i) {
            if (controlListeners[i] != receiver) continue;
            controlListeners[i] = NULL;
            receiver->flags &= ~1;
        }
    }
}

static void controlDispatch(void) {
    if (!atomic_load(&bound)) return;
    @synchronized (client) {
        dispatchFrame(pipeID);
        Callback event;
        while (dequeue(pipeID, &event)) {
            @try {
                controlStatsReady(&event);
                for (size_t i = 0; i < sizeof controlListeners / sizeof *controlListeners; ++i) {
                    ControlCallback *cb = controlListeners[i];
                    if (!cb || cb->code != event.code || !cb->methods ||
                        !cb->methods->size || !cb->methods->run) continue;
                    if (cb->methods->size(cb) == event.size && controlListeners[i] == cb)
                        cb->methods->run(cb, event.data);
                }
            } @finally {
                releaseEvent(pipeID);
            }
        }
    }
}

static void *controlService(const char *name) {
    if (!strcmp(name, "SteamAPI_GetHSteamUser")) return userHandle;
    if (!strcmp(name, "SteamAPI_RegisterCallback")) return controlRegister;
    if (!strcmp(name, "SteamAPI_UnregisterCallback")) return controlUnregister;
    if (!strcmp(name, "SteamAPI_RegisterCallResult")) return controlRegisterResult;
    if (!strcmp(name, "SteamAPI_UnregisterCallResult")) return controlUnregisterResult;
    if (!strcmp(name, "SteamAPI_RestartAppIfNecessary")) return needsLauncher;
    if (!strcmp(name, "SteamAPI_Shutdown")) return controlShutdown;
    if (!strcmp(name, "SteamAPI_RunCallbacks")) return controlDispatch;
    if (!strcmp(name, "SteamInternal_ContextInit")) return controlContext;
    if (!strcmp(name, "SteamInternal_FindOrCreateUserInterface")) return controlFind;
    if (!strcmp(name, "SteamInternal_SteamAPI_Init")) return controlConnect;
    return NULL;
}
