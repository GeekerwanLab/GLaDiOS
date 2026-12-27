# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Allowlisted, typed Steamworks C calls shared by the USB lab build and Mac.

h is an opaque interface reference, never a remote address. Each operation
must be exported by the game's own SDK at both ends. No general dlsym RPC,
raw structures containing pointers, login tokens, save or achievement writes.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

# Public builds whose arm64 libraries were verified against the local install.
GAMES = {
    48000: (18220724, "48cfecbad38c2631f81673ca75c59328004c7cf64fbd1882e582293c3a50c7cb"),
    457140: (27244950, "ba329af9231569ad25d32659748c667ef37db0e664174f146aa4dd9c86eae2b5"),
    2868840: (26655341, "f86a0dcdb61cba10763da260a7cfb030eaaf2510616d26689c4e527190cbef40"),
    3117820: (25901963, "13d6664465affc4f9a538455b6fb71ba2239dc6b2e2f7e28461860894111b8cc"),
}

TYPES = {"v": "void", "b": "bool", "i": "int32_t", "u": "uint32_t", "q": "uint64_t",
         "h": "void *", "s": "const char *"}
# The first letter is the result. All scalar arguments are widened to 64 bits.
CALLS = {
    "SteamAPI_IsSteamRunning": "b",
    "SteamAPI_RestartAppIfNecessary": "bu",
    "SteamAPI_Init": "b",
    "SteamAPI_InitSafe": "b",
    "SteamAPI_Shutdown": "v",
    "SteamAPI_GetHSteamUser": "i",
    "SteamAPI_GetHSteamPipe": "i",
    "SteamAPI_RunCallbacks": "v",
    "SteamAPI_ReleaseCurrentThreadMemory": "v",
    "SteamAPI_SteamNetworkingUtils_SteamAPI_v004": "h",
    "SteamAPI_ISteamNetworkingUtils_InitRelayNetworkAccess": "vh",
    "SteamAPI_ISteamInput_Init": "bhb",
    "SteamAPI_ISteamInput_Shutdown": "bh",
    "SteamAPI_ISteamInput_RunFrame": "vhb",
    "SteamAPI_ISteamInput_GetActionSetHandle": "qhs",
    "SteamAPI_ISteamInput_ActivateActionSet": "vhqq",
    "SteamAPI_ISteamInput_GetAnalogActionHandle": "qhs",
    "SteamAPI_ISteamInput_GetDigitalActionHandle": "qhs",
    "SteamAPI_ISteamUGC_SendQueryUGCRequest": "qhq",
    "SteamAPI_ISteamUGC_ReleaseQueryUGCRequest": "bhq",
    "SteamInternal_FindOrCreateUserInterface": "his",
    "SteamInternal_CreateInterface": "hs",
    "SteamAPI_ManualDispatch_Init": "v",
    "SteamAPI_ManualDispatch_RunFrame": "vi",
    "SteamAPI_ManualDispatch_FreeLastCallback": "vi",
}
# Older Steamworks.NET initializes its CSteamAPIContext through
# ISteamClient. Only inspect the existing client, user and pipe. There
# are no methods to create users, release pipes or start a server.
CLIENT_GETTERS = (
    "AppList", "Apps", "Controller", "Friends", "GameSearch", "GenericInterface",
    "HTMLSurface", "HTTP", "Input", "Inventory", "Matchmaking", "MatchmakingServers",
    "Music", "MusicRemote", "Networking", "ParentalSettings", "Parties", "RemotePlay",
    "RemoteStorage", "Screenshots", "UGC", "User", "UserStats", "Utils", "Video",
)
for interface in CLIENT_GETTERS:
    CALLS["SteamAPI_ISteamClient_GetISteam" + interface] = "hhis" if interface == "Utils" else "hhiis"

# SDK versions are part of the symbol. Never substitute a different version.
for name in ("User_v021", "User_v023", "UserStats_v012", "UserStats_v013", "Apps_v008",
             "Utils_v010", "Friends_v017", "Friends_v018", "Input_v006", "UGC_v016",
             "UGC_v017", "UGC_v020", "UGC_v021", "RemoteStorage_v016", "RemotePlay_v001",
             "RemotePlay_v002", "RemotePlay_v003", "Timeline_v001", "Timeline_v004",
             "Matchmaking_v009", "Networking_v006"):
    CALLS["SteamAPI_Steam" + name] = "h"

for interface, functions in {
    "User": {"BLoggedOn": "b", "GetHSteamUser": "i", "GetSteamID": "q",
             "GetPlayerSteamLevel": "i"},
    "Apps": {"BIsSubscribed": "b", "BIsLowViolence": "b", "BIsCybercafe": "b",
             "BIsVACBanned": "b", "GetCurrentGameLanguage": "s", "GetAvailableGameLanguages": "s",
             "BIsSubscribedApp": "bu", "BIsDlcInstalled": "bu", "GetDLCCount": "i",
             "BIsSubscribedFromFreeWeekend": "b", "BIsSubscribedFromFamilySharing": "b",
             "GetEarliestPurchaseUnixTime": "uu", "GetAppOwner": "q", "GetAppBuildId": "i",
             "BIsAppInstalled": "bu"},
    "Friends": {"GetPersonaName": "s", "GetPersonaState": "i"},
    "Utils": {"GetAppID": "u", "GetSecondsSinceAppActive": "u", "GetSecondsSinceComputerActive": "u",
              "GetConnectedUniverse": "i", "GetServerRealTime": "u", "GetSteamUILanguage": "s",
              "IsOverlayEnabled": "b", "BOverlayNeedsPresent": "b", "IsSteamRunningInVR": "b",
              "IsSteamInBigPictureMode": "b", "IsSteamRunningOnSteamDeck": "b",
              "IsSteamChinaLauncher": "b", "IsVRHeadsetStreamingEnabled": "b"},
    "UserStats": {"RequestCurrentStats": "b", "RequestGlobalStats": "qi", "GetNumAchievements": "u",
                  "GetAchievementName": "su", "GetAchievementDisplayAttribute": "sss",
                  "GetAchievementIcon": "is", "RequestUserStats": "qq"},
    "RemoteStorage": {"IsCloudEnabledForAccount": "b"},
    "UGC": {"GetNumSubscribedItems": "u", "GetItemState": "uq"},
    "RemotePlay": {"GetSessionCount": "u"},
}.items():
    for name, signature in functions.items():
        CALLS["SteamAPI_ISteam" + interface + "_" + name] = signature[0] + "h" + signature[1:]

# These operations are disabled on the iPad. They are not wire operations.
# Never dereference, log or export a path, a file buffer or a presence string.
DISABLED = {
    "SteamAPI_ISteamRemoteStorage_IsCloudEnabledForApp": "bh",
    "SteamAPI_ISteamRemoteStorage_FileWrite": "bhspi",
    "SteamAPI_ISteamRemoteStorage_FileWriteAsync": "qhspu",
    "SteamAPI_ISteamRemoteStorage_FileExists": "bhs",
    "SteamAPI_ISteamRemoteStorage_GetFileCount": "ih",
    "SteamAPI_ISteamRemoteStorage_GetFileTimestamp": "lhs",
    "SteamAPI_ISteamFriends_SetRichPresence": "bhss",
}

# Methods whose output buffers or callback lifetimes need dedicated adapters.
SPECIAL = (
    "SteamAPI_ISteamUser_UserHasLicenseForApp",
    "SteamInternal_SteamAPI_Init", "SteamAPI_InitFlat",
    "SteamAPI_ISteamClient_SetWarningMessageHook", "SteamAPI_ISteamUtils_SetWarningMessageHook",
    "SteamAPI_ISteamUGC_GetSubscribedItems",
    "SteamAPI_ISteamInput_GetConnectedControllers", "SteamAPI_ISteamUGC_CreateQueryUserUGCRequest",
    "SteamAPI_ManualDispatch_GetNextCallback", "SteamAPI_ManualDispatch_GetAPICallResult",
    "SteamAPI_ISteamApps_BGetDLCDataByIndex", "SteamAPI_ISteamApps_GetCurrentBetaName",
    "SteamAPI_ISteamUserStats_GetAchievement",
    "SteamAPI_ISteamUserStats_GetStatInt32", "SteamAPI_ISteamUserStats_GetStatFloat",
    "SteamAPI_ISteamUserStats_GetGlobalStatInt64", "SteamAPI_ISteamUserStats_GetGlobalStatDouble",
)
METHODS = tuple(CALLS) + SPECIAL
FINGERPRINT = hashlib.sha256(json.dumps([CALLS, SPECIAL, DISABLED], separators=(",", ":")).encode()).digest()


def emit(destination: Path) -> None:
    """Produce typed C wrappers before compiling the optional device library."""
    code = ["// Generated from Tools/MacLab/steam_usb_api.py. Do not edit.",
            "static const unsigned char deckUSBABI[32] = {" + ",".join(map(str, FINGERPRINT)) + "};",
            "enum DeckUSBOps {"]
    code += [f"    op_{name} = {i}," for i, name in enumerate(METHODS, 1)]
    code += ["};", "static const char *DeckUSBExpected(uint32_t app) {", "    switch (app) {"]
    for app, (_, digest) in GAMES.items():
        code.append(f'        case {app}: return "{digest}";')
    code += ["        default: return NULL;", "    }", "}"]
    for name, (result, *signature) in DISABLED.items():
        assert result in "bqil" and name not in METHODS
        types = {**TYPES, "p": "const void *", "l": "int64_t"}
        args = ", ".join(f"{types[t]} a{i}" for i, t in enumerate(signature))
        code.append(f"static {types[result]} usb_{name}({args}) {{")
        code += [f"    (void)a{i};" for i in range(len(signature))]
        # The isolated client has no remote files. Async writes return
        # k_uAPICallInvalid, never a successful completion.
        code.extend(["    return false;" if result == "b" else "    return 0;", "}"])
    for name, (result, *signature) in CALLS.items():
        args = ", ".join(f"{TYPES[t]} a{i}" for i, t in enumerate(signature)) or "void"
        code += [f"static {TYPES[result]} usb_{name}({args}) {{", "    DeckUSBPacket p = {0};"]
        for i, t in enumerate(signature):
            if t == "s":
                code.append(f"    DeckUSBString(&p, a{i});")
            elif t == "h":
                code.append(f"    p.arg[{i}] = DeckUSBHandle(a{i});")
            else:
                code.append(f"    p.arg[{i}] = (uint64_t)a{i};")
        code.append(f"    DeckUSBInvoke(op_{name}, &p);")
        if result == "h":
            code.append("    return DeckUSBPointer(p.result);")
        elif result == "s":
            code.append("    return DeckUSBCString(&p);")
        elif result != "v":
            code.append(f"    return ({TYPES[result]})p.result;")
        code.append("}")
    code += ['#include "DeckSteamBuffers.inc"', "static void *DeckUSBExport(const char *name) {"]
    code += [f'    if (!strcmp(name, "{name}")) return (void *)usb_{name};' for name in (*METHODS, *DISABLED)]
    code += ["    return NULL;", "}", ""]
    destination.write_text("\n".join(code))
