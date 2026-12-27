// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Parameter buffers stay on their original side of the connection.
// An initialization error is not a successful ESteamAPIInitResult.
static int32_t DeckUSBInitResult(DeckUSBPacket *p, uint32_t op, char *diagnostic) {
    if (diagnostic) diagnostic[0] = 0;
    if (!DeckUSBInvoke(op, p) || p->length > 1024 ||
        (p->length && p->data[p->length - 1])) return 1;
    if (diagnostic && p->length) memcpy(diagnostic, p->data, p->length);
    return (int32_t)p->result;
}
static int32_t usb_SteamAPI_InitFlat(char *diagnostic) {
    DeckUSBPacket p = {0};
    return DeckUSBInitResult(&p, op_SteamAPI_InitFlat, diagnostic);
}
static int32_t usb_SteamInternal_SteamAPI_Init(const char *versions, char *diagnostic) {
    DeckUSBPacket p = {0};
    // A NUL-delimited list of interface names is terminated by an empty name.
    if (versions) {
        for (;;) {
            bool end = !*versions;
            size_t offset = p.length;
            DeckUSBString(&p, versions);
            if (p.length > sizeof p.data) return 1;
            if (end) break;
            if (p.length == sizeof p.data) return 1;
            versions += p.length - offset;
        }
    }
    return DeckUSBInitResult(&p, op_SteamInternal_SteamAPI_Init, diagnostic);
}

// The client is the sole source of license results. Zero is a positive
// grant, so losing the link must never take the generic zero-return path.
static int32_t usb_SteamAPI_ISteamUser_UserHasLicenseForApp(void *user, uint64_t id, uint32_t app) {
    DeckUSBPacket p = {.arg = {DeckUSBHandle(user), id, app}};
    if (!id || !app || !DeckUSBInvoke(op_SteamAPI_ISteamUser_UserHasLicenseForApp, &p) ||
        p.length || p.result > 2) return 2; // k_EUserHasLicenseResultNoAuth
    return (int32_t)p.result;
}

// Match the offsets in CallbackMsg_t without copying tail padding or
// exposing any host pointer. The bytes are valid until FreeLastCallback.
typedef struct {
    int32_t user, id;
    uint8_t *payload;
    int32_t size;
} DeckUSBCb;
static _Thread_local uint8_t deckUSBPayload[DeckUSBMaxData] __attribute__((aligned(16)));
static bool usb_SteamAPI_ManualDispatch_GetNextCallback(int32_t pipe, DeckUSBCb *out) {
    if (!out) return false;
    DeckUSBPacket p = { .arg = {(uint64_t)pipe} };
    if (!DeckUSBInvoke(op_SteamAPI_ManualDispatch_GetNextCallback, &p) || !p.result || p.length < 8) return false;
    int32_t n = (int32_t)p.length - 8;
    memcpy(&out->user, p.data, 4);
    memcpy(&out->id, p.data + 4, 4);
    memcpy(deckUSBPayload, p.data + 8, n);
    out->payload = deckUSBPayload;
    out->size = n;
    return true;
}
static bool usb_SteamAPI_ManualDispatch_GetAPICallResult(int32_t pipe, uint64_t call, void *out,
                                                          int32_t size, int32_t expected, bool *failed) {
    if (failed) *failed = true;
    if (!out || size <= 0 || size >= DeckUSBMaxData) return false;
    DeckUSBPacket p = { .arg = {(uint64_t)pipe, call, (uint64_t)size, (uint64_t)expected} };
    if (!DeckUSBInvoke(op_SteamAPI_ManualDispatch_GetAPICallResult, &p) || p.length != (uint32_t)size + 1)
        return false;
    if (failed) *failed = p.data[0] != 0;
    if (p.result) memcpy(out, p.data + 1, size);
    return p.result != 0;
}

static bool usb_SteamAPI_ISteamApps_BGetDLCDataByIndex(void *apps, int32_t index,
                                                        uint32_t *id, bool *available, char *name, int32_t capacity) {
    if (!id || !available || !name || capacity <= 0 || capacity > DeckUSBMaxData - 5) return false;
    DeckUSBPacket p = { .arg = {DeckUSBHandle(apps), (uint64_t)index, (uint64_t)capacity} };
    if (!DeckUSBInvoke(op_SteamAPI_ISteamApps_BGetDLCDataByIndex, &p) || !p.result ||
        p.length < 6 || p.length > (uint32_t)capacity + 5 || p.data[p.length - 1]) return false;
    memcpy(id, p.data, 4);
    *available = p.data[4] != 0;
    memcpy(name, p.data + 5, p.length - 5);
    return true;
}

static int32_t DeckUSBAppText(uint32_t op, void *apps, char *out, int32_t capacity) {
    if (!out || capacity <= 0 || capacity > DeckUSBMaxData) return 0;
    out[0] = 0;
    DeckUSBPacket p = { .arg = {DeckUSBHandle(apps), (uint64_t)capacity} };
    if (!DeckUSBInvoke(op, &p) || p.length > (uint32_t)capacity) return 0;
    if (p.length) {
        if (p.data[p.length - 1]) return 0;
        memcpy(out, p.data, p.length);
    }
    return (int32_t)p.result;
}
static bool usb_SteamAPI_ISteamApps_GetCurrentBetaName(void *apps, char *out, int32_t capacity) {
    return DeckUSBAppText(op_SteamAPI_ISteamApps_GetCurrentBetaName, apps, out, capacity) != 0;
}

static bool DeckUSBStat(uint32_t op, void *stats, const char *key, void *out, uint32_t size) {
    if (!key || !out) return false;
    DeckUSBPacket p = { .arg = {DeckUSBHandle(stats)} };
    DeckUSBString(&p, key);
    if (!DeckUSBInvoke(op, &p) || !p.result || p.length != size) return false;
    memcpy(out, p.data, size);
    return true;
}
static bool usb_SteamAPI_ISteamUserStats_GetAchievement(void *stats, const char *key, bool *out) {
    return DeckUSBStat(op_SteamAPI_ISteamUserStats_GetAchievement, stats, key, out, sizeof *out);
}
static bool usb_SteamAPI_ISteamUserStats_GetStatInt32(void *stats, const char *key, int32_t *out) {
    return DeckUSBStat(op_SteamAPI_ISteamUserStats_GetStatInt32, stats, key, out, sizeof *out);
}
static bool usb_SteamAPI_ISteamUserStats_GetStatFloat(void *stats, const char *key, float *out) {
    return DeckUSBStat(op_SteamAPI_ISteamUserStats_GetStatFloat, stats, key, out, sizeof *out);
}

static bool usb_SteamAPI_ISteamUserStats_GetGlobalStatInt64(void *stats, const char *key, int64_t *out) {
    return DeckUSBStat(op_SteamAPI_ISteamUserStats_GetGlobalStatInt64, stats, key, out, sizeof *out);
}
static bool usb_SteamAPI_ISteamUserStats_GetGlobalStatDouble(void *stats, const char *key, double *out) {
    return DeckUSBStat(op_SteamAPI_ISteamUserStats_GetGlobalStatDouble, stats, key, out, sizeof *out);
}

// Desktop warnings can contain local paths. Register only a Mac-side
// diagnostic sink and never send a function pointer or raw text over USB.
typedef void (*DeckUSBWarning)(int32_t, const char *);
static void usb_SteamAPI_ISteamClient_SetWarningMessageHook(void *client, DeckUSBWarning callback) {
    DeckUSBPacket p = { .arg = {DeckUSBHandle(client), callback != NULL} };
    DeckUSBInvoke(op_SteamAPI_ISteamClient_SetWarningMessageHook, &p);
}
static void usb_SteamAPI_ISteamUtils_SetWarningMessageHook(void *utils, DeckUSBWarning callback) {
    DeckUSBPacket p = { .arg = {DeckUSBHandle(utils), callback != NULL} };
    DeckUSBInvoke(op_SteamAPI_ISteamUtils_SetWarningMessageHook, &p);
}

static int32_t usb_SteamAPI_ISteamInput_GetConnectedControllers(void *input, uint64_t *handles) {
    DeckUSBPacket p = { .arg = {DeckUSBHandle(input)} };
    if (!handles || !DeckUSBInvoke(op_SteamAPI_ISteamInput_GetConnectedControllers, &p) ||
        p.result > 16 || p.length != p.result * sizeof *handles) return 0;
    memcpy(handles, p.data, p.length);
    return (int32_t)p.result;
}

// SteamUGC016, 017 and 020 use a count of 64-bit IDs, not a byte count.
// Do not read past either the caller's vector or a single USB reply.
static uint32_t usb_SteamAPI_ISteamUGC_GetSubscribedItems(void *ugc, uint64_t *items, uint32_t count) {
    if (!items && count) return 0;
    uint32_t limit = DeckUSBMaxData / sizeof *items;
    if (count > limit) count = limit;
    DeckUSBPacket p = { .arg = {DeckUSBHandle(ugc), count} };
    if (!DeckUSBInvoke(op_SteamAPI_ISteamUGC_GetSubscribedItems, &p) ||
        p.result > count || p.length != p.result * sizeof *items) return 0;
    if (p.length) memcpy(items, p.data, p.length);
    return (uint32_t)p.result;
}

static uint64_t usb_SteamAPI_ISteamUGC_CreateQueryUserUGCRequest(void *ugc, uint32_t account,
        int32_t list, int32_t kind, int32_t order, uint32_t creator, uint32_t consumer, uint32_t page) {
    uint32_t fields[] = {account, (uint32_t)list, (uint32_t)kind, (uint32_t)order, creator, consumer, page};
    DeckUSBPacket p = { .arg = {DeckUSBHandle(ugc)}, .length = sizeof fields };
    memcpy(p.data, fields, sizeof fields);
    return DeckUSBInvoke(op_SteamAPI_ISteamUGC_CreateQueryUserUGCRequest, &p) ? p.result : UINT64_MAX;
}
