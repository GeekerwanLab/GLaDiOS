// SPDX-License-Identifier: GPL-3.0-only
// CoreCLR's native import resolver can bind the same libraries already
// placed for the game. Never pass a guest pathname to the system loader,
// search other modules, or provide a substitute for the Steam client.
#include "DeckLaunchEvent.h"

static bool (*deckSteamRunning)(void);
static bool DeckReportSteamRunning(void) {
    bool result = deckSteamRunning();
    // The managed caller can be a worker. Do not pass through the
    // main-thread-only runtime issue handler or wait on the guest UI.
    DeckObserveService(DeckServiceSteamClient, result ? 1 : 0);
    return result;
}

const void *DeckCLRNative(const char *module, const char *symbol) {
    if (!module || !symbol || !*symbol || strnlen(symbol, 256) == 256 ||
        strspn(symbol, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_") != strlen(symbol))
        return NULL;
    const char *leaf = NULL;
    if ((!strcmp(module, "steam_api") || !strcmp(module, "libsteam_api.dylib")) &&
        (!strncmp(symbol, "SteamAPI_", 9) || !strncmp(symbol, "SteamInternal_", 14) ||
         !strncmp(symbol, "SteamGameServer_", 16))) leaf = "libsteam_api.dylib";
    if ((!strcmp(module, "fmod") || !strcmp(module, "libfmod.dylib")) &&
        !strncmp(symbol, "FMOD_", 5)) leaf = "libfmod.dylib";
    if ((!strcmp(module, "fmodstudio") || !strcmp(module, "libfmodstudio.dylib")) &&
        !strncmp(symbol, "FMOD_Studio_", 12)) leaf = "libfmodstudio.dylib";
    if (!strcmp(module, "sentry-godot") && !strncmp(symbol, "csharp_interop_", 15))
        leaf = "libsentry.macos.release.dylib";
    if (!leaf) return NULL;
    size_t index = 0;
    for (size_t i = 0; i < carried.count; ++i) {
        const char *path = carried.libraries[i].path;
        const char *last = path ? strrchr(path, '/') : NULL;
        if (!last || strcmp(last + 1, leaf)) continue;
        if (index) return NULL;
        index = i + 1;
    }
    if (!index) return NULL;
    void *value = placed_symbol(0, index, symbol, true);
    if (!value || gl_library_at(&carried, (uintptr_t)value) != &carried.libraries[index - 1]) return NULL;
#if GLADIOS_MAC_STEAM_USB
    if (!strcmp(leaf, "libsteam_api.dylib")) {
        extern void *DeckUSBResolve(const char *, const char *, void *);
        value = DeckUSBResolve(carried.libraries[index - 1].path, symbol, value);
        if (!value) return NULL;
    }
#endif
    if (strcmp(symbol, "SteamAPI_IsSteamRunning")) return value;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ deckSteamRunning = (bool (*)(void))value; });
    return deckSteamRunning == (bool (*)(void))value ? (void *)DeckReportSteamRunning : value;
}
