# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""USB MacLab host. Use the original per-game Steamworks library on macOS.

The dispatcher has no client emulation, arbitrary dynamic calls, path access,
account sign-in, cloud file operations, ticket export, or achievement writes.
Only opaque references and bounded return values cross the connection.
"""
from __future__ import annotations

import ctypes as C
import hashlib
import hmac
import os
from pathlib import Path
import re
import secrets
import socket
import struct
import subprocess
import time

from steam_usb_api import CALLS, GAMES, FINGERPRINT, METHODS

PLAN = struct.Struct("<IIII32s32s")
REQUEST = struct.Struct("<II4Q")
REPLY = struct.Struct("<IIQ")
MAX_DATA = 4096
UINT64 = (1 << 64) - 1
U32, I32, U64 = C.c_uint32, C.c_int32, C.c_uint64
PTR, CSTR, BOOL = C.c_void_p, C.c_char_p, C.c_bool
TYPES = {"b": BOOL, "i": I32, "u": U32, "q": U64, "h": PTR, "s": CSTR, "v": None}
PRE_INIT = frozenset({"SteamAPI_IsSteamRunning", "SteamAPI_RestartAppIfNecessary",
                      "SteamAPI_Init", "SteamAPI_InitSafe", "SteamAPI_InitFlat",
                      "SteamInternal_SteamAPI_Init"})
INITIALIZERS = PRE_INIT - {"SteamAPI_IsSteamRunning", "SteamAPI_RestartAppIfNecessary"}
# Exact packed byte counts on the verified Darwin SDKs. This transport
# cannot carry pointer-bearing events, login messages, chat, auth sessions,
# networking payloads, remote files, or arbitrary SteamAPICall_t results.
CALLBACKS = {
    101: 1, 102: 8, 103: 4,  # server connection status
    703: 16, 704: 1,         # call completion and shutdown
    1005: 4,                 # DLC status
    1101: 20, 1108: 8, 1112: 12,  # user stats, unload, global stats
    2801: 8, 2802: 8,       # controller connections
    3401: 280,               # result for a tracked Workshop query
}
RESULTS = frozenset({1101, 1112, 3401})


class USBError(Exception):
    """Safe to show. Never include an SDK diagnostic, an argument or a path."""


class Message(C.Structure):
    _fields_ = (("user", I32), ("code", I32), ("payload", PTR), ("length", I32))


def require(allowed: bool, message: str = "Invalid USB request") -> None:
    if not allowed:
        raise USBError(message)


def ticket(app: int, lifetime: int = 150) -> bytes:
    require(app in GAMES and 1 <= lifetime <= 210)
    return PLAN.pack(1, app, 49152 + secrets.randbelow(16384), int(time.time()) + lifetime,
                     bytes.fromhex(GAMES[app][1]), secrets.token_bytes(32))


def receive(link, size: int, *, eof=False) -> bytes:
    out = bytearray()
    while len(out) < size:
        chunk = link.recv(size - len(out))
        if not chunk:
            if eof and not out:
                return b""
            raise USBError("USB connection interrupted")
        out.extend(chunk)
    return bytes(out)


def handshake(link, plan: bytes) -> None:
    ver, app, port, until, digest, key = PLAN.unpack(plan)
    require(ver == 1 and app in GAMES and 49152 <= port <= 65535 and
            0 <= until - int(time.time()) <= 240 and digest.hex() == GAMES[app][1], "Expired or invalid plan")
    hello = receive(link, 64)
    proof = hmac.digest(key, plan[:48] + FINGERPRINT + hello[:32], "sha256")
    require(hmac.compare_digest(proof, hello[32:]), "USB peer or ABI mismatch")
    link.sendall(hmac.digest(key, hello, "sha256"))


def sdk_library(file: Path, app: int):
    """Caller stages the original signed bundle under a private temporary root."""
    require(app in GAMES and file.name == "libsteam_api.dylib" and not file.is_symlink()
            and file.is_file() and 0 < file.stat().st_size < 2 << 20, "Invalid game SDK")
    require(hashlib.sha256(file.read_bytes()).hexdigest() == GAMES[app][1], "Unrecognized SDK build")
    team = {457140: "Q55YTJ84EN", 48000: "528D8NAK56"}.get(app)
    flags = [f'-R=anchor apple generic and certificate leaf[subject.OU] = "{team}"'] if team else []
    check = subprocess.run(["codesign", "--verify", "--strict", "--architecture", "arm64", *flags, file],
                           capture_output=True, timeout=15)
    require(check.returncode == 0, "Invalid SDK signature")
    require(file.is_absolute() and file.resolve() == file, "Expected private SDK staging directory")
    # Darwin RTLD_FIRST restricts dlsym to the image that was checked.
    return C.CDLL(str(file), mode=os.RTLD_NOW | os.RTLD_LOCAL | 0x100)


def interface_kind(version: bytes) -> str:
    match = re.fullmatch(rb"(Steam[A-Za-z]+|STEAM[A-Z]+_INTERFACE_(?:VERSION_?|V))([0-9]{3})", version)
    require(match is not None, "Invalid SDK interface")
    return match[1].split(b"_")[0].decode().lower()


# Versioned getters must return the exact ABI of the verified SDK. Never
# use an arbitrary interface supplied by the transport as an object of a
# different version. Game server interfaces are not part of this mode.
COMMON_INTERFACES = frozenset(b"""
    SteamController008 SteamFriends017 SteamInput006 SteamMatchGameSearch001
    SteamMatchMaking009 SteamMatchMakingServers002 SteamNetworking006
    SteamNetworkingMessages002 SteamNetworkingSockets012 SteamNetworkingUtils004
    SteamParties002 SteamUtils010 STEAMAPPS_INTERFACE_VERSION008
    STEAMHTMLSURFACE_INTERFACE_VERSION_005 STEAMHTTP_INTERFACE_VERSION003
    STEAMINVENTORY_INTERFACE_V003 STEAMMUSICREMOTE_INTERFACE_VERSION001
    STEAMMUSIC_INTERFACE_VERSION001 STEAMPARENTALSETTINGS_INTERFACE_VERSION001
    STEAMREMOTESTORAGE_INTERFACE_VERSION016 STEAMSCREENSHOTS_INTERFACE_VERSION003
    STEAMUSERSTATS_INTERFACE_VERSION012
""".split())
SDK_INTERFACES = {
    457140: COMMON_INTERFACES | frozenset(b"""
        SteamClient020 SteamUser021 STEAMAPPLIST_INTERFACE_VERSION001
        STEAMREMOTEPLAY_INTERFACE_VERSION001 STEAMUGC_INTERFACE_VERSION016
        STEAMVIDEO_INTERFACE_V002
    """.split()),
    3117820: COMMON_INTERFACES | frozenset(b"""
        SteamClient020 SteamUser023 STEAMAPPLIST_INTERFACE_VERSION001
        STEAMREMOTEPLAY_INTERFACE_VERSION001 STEAMUGC_INTERFACE_VERSION017
        STEAMVIDEO_INTERFACE_V002
    """.split()),
    2868840: COMMON_INTERFACES | frozenset(b"""
        SteamClient021 SteamUser023 STEAMREMOTEPLAY_INTERFACE_VERSION002
        STEAMTIMELINE_INTERFACE_V001 STEAMUGC_INTERFACE_VERSION020 STEAMVIDEO_INTERFACE_V007
    """.split()),
}


def text_args(payload: bytes, n: int) -> list[bytes]:
    if not n:
        require(not payload)
        return []
    require(payload.endswith(b"\0"))
    values = payload[:-1].split(b"\0")
    require(len(values) == n and all(len(a) < 1024 for a in values))
    return values


class Session:
    def __init__(self, lib, app: int, owner: int, report, *, isolate=False):
        self.lib, self.app, self.owner, self.report = lib, app, owner, report
        self.isolate = isolate
        self.initialized = self.verified = self.manual = self.pending = False
        self.outstanding = None
        self.queries = {}
        self.subscriptions = set()
        self.warning_sinks = {}
        self.input = None
        self.connected = set()
        self.action_sets = set()
        self.interfaces = {}
        self.apps = {app}
        self.pipe = self.user = self.steam_id = 0
        self.observed = set()
        self.count = self.frames = 0
        self.last_check = 0.0
        self.online = None

    def invoke(self, name, result, types, *args):
        require(name in METHODS and len(args) == len(types))
        try:
            fn = getattr(self.lib, name)
        except AttributeError:
            raise USBError("Missing export " + name) from None
        fn.argtypes = types
        fn.restype = result
        return fn(*args)

    def interface(self, name):
        version = "User_v021" if self.app == 457140 else "User_v023"
        symbol = "SteamAPI_Steam" + {"Apps": "Apps_v008", "Utils": "Utils_v010", "User": version}[name]
        value = self.invoke(symbol, PTR, [])
        require(bool(value), "No SDK interface " + name)
        return value

    def verify(self):
        # Every decision below comes from the actual library and desktop client.
        # A real offline session can own a game without BLoggedOn being true.
        apps, utils, user = self.interface("Apps"), self.interface("Utils"), self.interface("User")
        current = self.invoke("SteamAPI_ISteamUtils_GetAppID", U32, [PTR], utils)
        require(current == self.app, "Desktop game mismatch")
        require(self.invoke("SteamAPI_ISteamApps_BIsSubscribed", BOOL, [PTR], apps) and
                self.invoke("SteamAPI_ISteamApps_BIsSubscribedApp", BOOL, [PTR, U32], apps, self.app),
                "Steam did not confirm a subscription")
        identity = self.invoke("SteamAPI_ISteamUser_GetSteamID", U64, [PTR], user)
        require(identity != 0 and (self.isolate or identity == self.owner), "Steam account mismatch")
        require(self.steam_id in (0, identity), "Desktop session changed")
        if not self.verified:
            self.steam_id = identity
            self.pipe = self.invoke("SteamAPI_GetHSteamPipe", I32, [])
            self.user = self.invoke("SteamAPI_GetHSteamUser", I32, [])
            require(self.pipe > 0 and self.user > 0, "Missing client pipe or user")
            self.online = self.invoke("SteamAPI_ISteamUser_BLoggedOn", BOOL, [PTR], user)
            self.report("Steam verified game and subscription. " +
                        ("BLoggedOn true." if self.online else "BLoggedOn false."))
            count = self.invoke("SteamAPI_ISteamApps_GetDLCCount", I32, [PTR], apps)
            require(0 <= count <= 4096)
            for index in range(count):
                ok, dlc = self.dlc(apps, index, 256)
                if ok:
                    self.apps.add(struct.unpack_from("<I", dlc)[0])
        else:
            online = self.invoke("SteamAPI_ISteamUser_BLoggedOn", BOOL, [PTR], user)
            if self.online != online:
                self.report("Client connection changed. " + ("BLoggedOn true." if online else "BLoggedOn false."))
                self.online = online
        self.verified = True
        self.last_check = time.monotonic()

    def remember(self, kind: str, value) -> int:
        if not value:
            return 0
        for token, pair in self.interfaces.items():
            if pair == (kind, value):
                return token
        require(len(self.interfaces) < 127, "Too many SDK interfaces")
        token = len(self.interfaces) + 1
        self.interfaces[token] = (kind, value)
        return token

    def lookup(self, name, token):
        kind = name.split("_")[1][1:].lower()
        require(token in self.interfaces and self.interfaces[token][0] == kind, "Invalid SDK interface reference")
        return self.interfaces[token][1]

    def check_pipe(self, raw):
        require(self.verified and self.manual and raw == self.pipe, "Unexpected SDK pipe")

    def dispatch(self, name, args, data):
        require(name in METHODS)
        if name not in self.observed:
            self.observed.add(name)
            self.report("SDK " + name)
        if name not in PRE_INIT:
            require(self.verified, "SDK session is not initialized")
        if self.verified and time.monotonic() - self.last_check > 15:
            self.verify()
        if name in INITIALIZERS:
            require(not self.initialized)
        if name in ("SteamInternal_SteamAPI_Init", "SteamAPI_InitFlat"):
            require(not any(args))
            error = C.create_string_buffer(1024)
            if name == "SteamAPI_InitFlat":
                require(not data)
                rc = self.invoke(name, I32, [PTR], error)
            else:
                require(not data or data == b"\0" or data.endswith(b"\0\0"))
                require(all(re.fullmatch(rb"[a-zA-Z0-9_]{1,96}", s) for s in data.split(b"\0") if s))
                rc = self.invoke(name, I32, [CSTR, PTR], data or None, error)
            if rc == 0:
                self.initialized = True
                self.verify()
            return rc, error.raw if rc else b""
        if name not in CALLS:
            return self.buffered(name, args, data)
        result, *sig = CALLS[name]
        require(not any(args[len(sig):]))
        texts = iter(text_args(data, sig.count("s")))
        inputs = []
        for raw, key in zip(args, sig):
            if key == "h":
                value = self.lookup(name, raw)
            elif key == "s":
                require(raw == 0)
                value = next(texts)
            else:
                value = TYPES[key](raw).value
                require(value & UINT64 == raw)
            inputs.append(value)
        if name == "SteamAPI_RestartAppIfNecessary":
            require(not self.initialized and inputs[0] == self.app)
        if name.startswith("SteamInternal_FindOrCreate"):
            require(inputs[0] in (0, self.user))
        client_getter = name.startswith("SteamAPI_ISteamClient_GetISteam")
        if (client_getter or name.startswith("SteamInternal_")) and result == "h":
            version = inputs[-1]
            require(version in SDK_INTERFACES.get(self.app, ()), "Unrecognized interface version")
            require((interface_kind(version) == "steamclient") == (name == "SteamInternal_CreateInterface"),
                    "Unexpected client interface")
        elif result == "h":
            # Standalone accessors encode the interface and version in the export.
            stem, version = name.removeprefix("SteamAPI_").rsplit("_v", 1)
            kind = stem.split("_")[0].lower()
            require(any(interface_kind(v) == kind and v.endswith(version.encode("ascii"))
                        for v in SDK_INTERFACES.get(self.app, ())), "Wrong SDK accessor")
        if client_getter:
            require(inputs[-2] == self.pipe, "Mismatched client pipe")
            if len(inputs) == 4:
                require(inputs[1] in (0, self.user), "Mismatched client user")
            if not name.endswith("_GetISteamGenericInterface"):
                expected = name.split("_GetI")[1].lower()
                if expected == "steamgamesearch":
                    expected = "steammatchgamesearch"
                require(interface_kind(inputs[-1]) == expected, "Mismatched SDK getter")
        if name.startswith("SteamAPI_ISteamApps_") and sig == ["h", "u"]:
            require(inputs[1] in self.apps, "Unrelated app query refused")
        if name == "SteamAPI_ISteamUGC_GetItemState":
            require(inputs[1] in self.subscriptions, "Unknown Workshop item")
        if name == "SteamAPI_ISteamInput_ActivateActionSet":
            require(self.app == 457140 and self.input and self.input == inputs[0],
                    "Steam Input is not active for this game")
            device, action = inputs[1:]
            if not device or not action:
                return 0, b""
            require(action in self.action_sets, "Unknown action set")
            require(device == UINT64 or device in self.connected, "Controller not in this session")
            # An all-controllers request only applies to devices already
            # observed by this guest and still connected to this client.
            # Do not pass a wildcard or a stale handle to the desktop.
            observed = self.connected if device == UINT64 else {device}
            if observed:
                current = set(self.controller_list(self.input))
                self.connected.intersection_update(current)
                for live in sorted(observed & self.connected):
                    self.invoke(name, None, [PTR, U64, U64], self.input, live, action)
            return 0, b""
        elif name.startswith("SteamAPI_ISteamInput_Get") and name.endswith("Handle"):
            require(0 < len(inputs[1]) <= 255, "Invalid action name")
        if name == "SteamAPI_ISteamUserStats_RequestGlobalStats":
            require(0 <= inputs[1] <= 60, "Invalid global history window")
        if name.endswith("_RequestUserStats"):
            require(inputs[1] == self.steam_id)
        if name.endswith("_GetAchievementName"):
            require(inputs[1] < 100000)
        if name in ("SteamAPI_ISteamUGC_SendQueryUGCRequest", "SteamAPI_ISteamUGC_ReleaseQueryUGCRequest"):
            # The documented invalid handle can propagate through a game's
            # startup code after either a policy refusal or a client error.
            # Neither sending nor releasing it should tear down other APIs.
            if inputs[1] == UINT64:
                return 0, b""
            require(self.queries.get(inputs[1]) == inputs[0], "Unknown Workshop query")
        if name == "SteamAPI_ManualDispatch_RunFrame":
            self.check_pipe(args[0])
            self.frames += 1
        if name == "SteamAPI_ManualDispatch_FreeLastCallback":
            self.check_pipe(args[0])
            require(self.pending)
            self.pending = False
            self.outstanding = None
        if result == "h":
            kind = (interface_kind(inputs[-1]) if client_getter or name.startswith("SteamInternal_") else
                    name.removeprefix("SteamAPI_").split("_")[0].lower())
        if name == "SteamAPI_Shutdown":
            self.release_resources()
        value = self.invoke(name, TYPES[result], [TYPES[t] for t in sig], *inputs)
        if name == "SteamAPI_ISteamInput_Init" and value:
            self.input = inputs[0]
            self.connected.clear()
            self.action_sets.clear()
        if (self.app == 457140 and name == "SteamAPI_ISteamInput_GetActionSetHandle" and
                value and self.input == inputs[0]):
            require(len(self.action_sets) < 256 or value in self.action_sets)
            self.action_sets.add(value)
        if name == "SteamAPI_ISteamInput_Shutdown" and value:
            self.input = None
            self.connected.clear()
            self.action_sets.clear()
        if name == "SteamAPI_ISteamUGC_ReleaseQueryUGCRequest" and value:
            self.queries.pop(inputs[1], None)
        if name in INITIALIZERS and value:
            self.initialized = True
            self.verify()
        if name == "SteamAPI_ManualDispatch_Init":
            self.manual = True
        if name == "SteamAPI_Shutdown":
            self.initialized = self.verified = False
        if result == "h":
            return self.remember(kind, value), b""
        if result == "s":
            return 0, value + b"\0" if value is not None else b""
        return int(value or 0), b""

    def dlc(self, apps, index, capacity):
        require(0 <= index < 4096 and 0 < capacity <= MAX_DATA - 5)
        key, available = U32(), BOOL()
        buf = C.create_string_buffer(capacity)
        ok = self.invoke("SteamAPI_ISteamApps_BGetDLCDataByIndex", BOOL,
                         [PTR, I32, PTR, PTR, PTR, I32], apps, index, C.byref(key),
                         C.byref(available), buf, capacity)
        return ok, struct.pack("<I?", key.value, available.value) + buf.value[:capacity-1] + b"\0" if ok else b""

    def payload_in_scope(self, code, payload):
        if code not in CALLBACKS or len(payload) != CALLBACKS[code]:
            return False
        if code == 1005:
            return struct.unpack("<I", payload)[0] in self.apps
        if code in (1101, 1112) and struct.unpack_from("<Q", payload)[0] != self.app:
            return False
        if code in (1101, 1108):
            return struct.unpack_from("<Q", payload, len(payload) - 8)[0] == self.steam_id
        if code == 3401:
            return struct.unpack_from("<Q", payload)[0] in self.queries
        return code != 703

    def accept_callback(self, code, payload):
        # A SteamAPICallCompleted_t is a notification, not the result.
        # Authorize just one read of its exact handle, type and byte count.
        self.outstanding = None
        if code != 703:
            return self.payload_in_scope(code, payload)
        if len(payload) != CALLBACKS[703]:
            return False
        handle, kind, size = struct.unpack("<QiI", payload)
        if not handle or kind not in RESULTS or size != CALLBACKS[kind]:
            if kind not in self.observed:
                self.report("Filtered unsupported Steam callback type " + str(kind))
                self.observed.add(kind)
            return False
        self.outstanding = (handle, kind, size)
        return True

    def controller_list(self, obj):
        handles = (U64 * 16)()
        count = self.invoke("SteamAPI_ISteamInput_GetConnectedControllers", I32, [PTR, PTR], obj, handles)
        require(0 <= count <= len(handles))
        return handles[:count]

    def buffered(self, name, args, data):
        ref, index, size, expected = args
        if name == "SteamAPI_ManualDispatch_GetNextCallback":
            self.check_pipe(ref)
            require(not self.pending and not (index or size or expected or data))
            msg = Message()
            for _ in range(256):
                ok = self.invoke(name, BOOL, [I32, PTR], ref, C.byref(msg))
                if not ok:
                    return False, b""
                self.pending = True
                if (msg.code in CALLBACKS and msg.length == CALLBACKS[msg.code] and
                        msg.user in (0, self.user) and msg.payload):
                    payload = C.string_at(msg.payload, msg.length)
                    if not self.accept_callback(msg.code, payload):
                        self.free_callback()
                        continue
                    return True, struct.pack("<ii", msg.user, msg.code) + payload
                self.free_callback()
            raise USBError("Too many unsupported callback records")
        if name == "SteamAPI_ManualDispatch_GetAPICallResult":
            self.check_pipe(ref)
            require(not data and self.pending and self.outstanding == (index, expected, size),
                    "Unexpected callback type, size or lifetime")
            self.outstanding = None
            failed, buf = BOOL(True), C.create_string_buffer(size)
            ok = self.invoke(name, BOOL, [I32, U64, PTR, I32, I32, PTR], ref, index, buf, size, expected,
                             C.byref(failed))
            if not ok or failed.value or not self.payload_in_scope(expected, buf.raw):
                return False, b"\1" + bytes(size)
            return True, b"\0" + buf.raw
        obj = self.lookup(name, ref)
        require(not expected)
        if name == "SteamAPI_ISteamUser_UserHasLicenseForApp":
            require(not data and self.app == 457140 and self.verified and self.initialized)
            require(index and index == self.steam_id and size in self.apps, "Unrelated license query refused")
            require(obj == self.interface("User"), "Unrecognized user interface")
            result = self.invoke(name, I32, [PTR, U64, U32], obj, index, size)
            require(result in (0, 1, 2), "Unexpected SDK license result")
            return result, b""
        if name.endswith("_SetWarningMessageHook"):
            require(index in (0, 1) and not size and not data)
            # A paired Mac never runs an iPad code pointer. Do not convert
            # the text parameter to a Python string or echo it into a log.
            sink = C.CFUNCTYPE(None, I32, PTR)(lambda level, message: None) if index else None
            self.invoke(name, None, [PTR, PTR], obj, sink)
            self.warning_sinks[name] = (obj, sink)
            return 0, b""
        if name == "SteamAPI_ISteamInput_GetConnectedControllers":
            require(not (index or size or data))
            handles = self.controller_list(obj)
            if self.app == 457140 and self.input == obj:
                self.connected = {h for h in handles if h not in (0, UINT64)}
            return len(handles), struct.pack(f"<{len(handles)}Q", *handles)
        if name == "SteamAPI_ISteamUGC_GetSubscribedItems":
            require(not (size or data) and 0 <= index <= MAX_DATA // 8)
            # The game can pass a zero-length array. Keep a non-null
            # scratch slot on the Mac even when the requested size is 0.
            items = (U64 * max(index, 1))()
            count = self.invoke(name, U32, [PTR, PTR, U32], obj, items, index)
            require(0 <= count <= index)
            self.subscriptions = set(items[:count])
            return count, bytes(items)[:8 * count]
        if name == "SteamAPI_ISteamUGC_CreateQueryUserUGCRequest":
            require(not (index or size) and len(data) == 28)
            account, which, match, order, creator, consumer, page = struct.unpack("<IiiiIII", data)
            # Permit only the signed-in user's subscribed items for this
            # verified game. Downloads, file paths and mutations stay out.
            scope = (
                ("owner", account == self.steam_id & 0xffffffff),
                ("list", which == 6),
                ("creator", creator in (0, self.app)),
                ("consumer", consumer == self.app),
                ("page", 1 <= page <= 32),
                ("type", -1 <= match <= 13),
                ("order", 0 <= order <= 6),
                ("limit", len(self.queries) < 16),
            )
            refusals = [key for key, valid in scope if not valid]
            if refusals:
                reason = "Refused Workshop query: " + ", ".join(refusals)
                if reason not in self.observed:
                    self.observed.add(reason)
                    self.report(reason)
                return UINT64, b""
            handle = self.invoke(name, U64, [PTR, U32, I32, I32, I32, U32, U32, U32],
                                 obj, account, which, match, order, creator, consumer, page)
            if handle != UINT64:
                self.queries[handle] = obj
            return handle, b""
        if name == "SteamAPI_ISteamApps_BGetDLCDataByIndex":
            require(not data)
            return self.dlc(obj, index, size)
        if name == "SteamAPI_ISteamApps_GetCurrentBetaName":
            require(not data and not size and 0 < index <= MAX_DATA)
            buf = C.create_string_buffer(index)
            code = self.invoke(name, BOOL, [PTR, PTR, I32], obj, buf, index)
            return code, buf.value[:index-1] + b"\0"
        require(not size and not index)
        (key,) = text_args(data, 1)
        kind = {"GetAchievement": BOOL, "GetStatInt32": I32, "GetStatFloat": C.c_float,
                "GetGlobalStatInt64": C.c_int64, "GetGlobalStatDouble": C.c_double}[name.split("_")[-1]]
        out = kind()
        ok = self.invoke(name, BOOL, [PTR, CSTR, PTR], obj, key, C.byref(out))
        return ok, bytes(out) if ok else b""

    def free_callback(self):
        if self.pending and self.initialized:
            self.invoke("SteamAPI_ManualDispatch_FreeLastCallback", None, [I32], self.pipe)
            self.pending = False
            self.outstanding = None

    def serve(self, link):
        try:
            while True:
                header = receive(link, REQUEST.size, eof=True)
                if not header:
                    break
                op, n, *args = REQUEST.unpack(header)
                require(n <= MAX_DATA and op <= len(METHODS))
                data = receive(link, n)
                if op:
                    name = METHODS[op-1]
                    code, result = self.dispatch(name, args, data)
                    self.count += 1
                else:
                    require(not any(args) and re.fullmatch(rb"Steam(?:API|Internal)_[A-Za-z0-9_]{1,104}\0", data))
                    if data not in self.observed:
                        self.observed.add(data)
                        self.report("Unavailable " + data[:-1].decode("ascii"))
                    code, result = 0, b""
                require(len(result) <= MAX_DATA)
                link.sendall(REPLY.pack(op, len(result), code & UINT64) + result)
                if op and name == "SteamAPI_Shutdown":
                    break
        finally:
            self.close()

    def release_resources(self):
        self.free_callback()
        for handle, obj in self.queries.items():
            self.invoke("SteamAPI_ISteamUGC_ReleaseQueryUGCRequest", BOOL, [PTR, U64], obj, handle)
        self.queries.clear()
        self.subscriptions.clear()
        self.connected.clear()
        self.action_sets.clear()
        if self.input:
            self.invoke("SteamAPI_ISteamInput_Shutdown", BOOL, [PTR], self.input)
            self.input = None
        for name, (obj, sink) in self.warning_sinks.items():
            if sink:
                self.invoke(name, None, [PTR, PTR], obj, None)
        self.warning_sinks.clear()

    def close(self):
        self.release_resources()
        if self.initialized:
            self.invoke("SteamAPI_Shutdown", None, [])
            self.initialized = self.verified = False
        self.interfaces.clear()
        self.report(f"Closed Steam session. Calls {self.count}, frames {self.frames}.")
