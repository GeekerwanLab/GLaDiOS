# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""No Steam, game, accounts, paired device or internet required."""
from contextlib import asynccontextmanager
import hashlib
import hmac
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import steam_usb
import steam_usb_api as api
from steam_usb_host import (MAX_DATA, PLAN, REQUEST, Session, USBError, handshake,
                            interface_kind, receive, text_args, ticket)


class MemoryFiles:
    """One locked cache directory. No connection or Steam calls."""
    def __init__(self):
        self.files = {}
        self.fail_write = self.fail_cleanup = self.offline = False
        self.replace_during_write = self.replace_on_read = None
        self.final = steam_usb.CACHE + "/" + steam_usb.REQUEST

    @asynccontextmanager
    async def connect(self, *args):
        if self.offline:
            raise ConnectionError("detached")
        yield self

    async def listdir(self, path):
        assert path == steam_usb.CACHE
        return [name.split("/")[-1] for name in self.files]

    async def stat(self, path):
        return {"st_ifmt": "S_IFREG", "st_size": len(self.files[path])}

    async def set_file_contents(self, path, data):
        assert path not in self.files
        self.files[path] = data[:3] if self.fail_write else data
        if self.replace_during_write:
            self.files[self.final] = self.replace_during_write
        if self.fail_write:
            raise OSError("partial write")

    async def get_file_contents(self, path):
        result = self.files[path]
        if self.replace_on_read and path == self.final:
            self.files[path] = self.replace_on_read
        return result

    async def rename(self, source, dest):
        assert dest not in self.files
        self.files[dest] = self.files.pop(source)

    async def rm(self, path):
        if self.fail_cleanup:
            raise RuntimeError("cleanup failed")
        del self.files[path]


class RequestTests(unittest.IsolatedAsyncioTestCase):
    async def test_retry_without_launch_after_disconnect(self):
        for app in (457140, 2868840, 3117820):
            for _ in range(4):
                fs = MemoryFiles()
                with patch.object(steam_usb, "container", fs.connect), patch("time.time", return_value=1000) as now:
                    first = ticket(app)
                    await steam_usb.arm(fs, first)
                    fs.offline = True
                    with self.assertRaises(ConnectionError):
                        await steam_usb.disarm(None, None, first)
                    fs.offline = False
                    now.return_value = 1150
                    with self.assertRaises(USBError):
                        await steam_usb.arm(fs, ticket(app))
                    self.assertEqual(fs.files, {fs.final: first})
                    now.return_value = 1210
                    fresh = ticket(app)
                    await steam_usb.arm(fs, fresh)
                    await steam_usb.disarm(None, None, first)
                    self.assertEqual(fs.files, {fs.final: fresh})
                    await steam_usb.disarm(None, None, fresh)
                    self.assertFalse(fs.files)

    async def test_partial_write_and_error_identity(self):
        for _ in range(12):
            fs = MemoryFiles()
            fs.fail_write = True
            with self.assertRaisesRegex(OSError, "partial write"):
                await steam_usb.arm(fs, ticket(457140))
            self.assertFalse(fs.files)
        fs.fail_cleanup = True
        with self.assertRaisesRegex(OSError, "partial write"):
            await steam_usb.arm(fs, ticket(457140))

    async def test_replaced_request_survives_recovery_and_cleanup(self):
        with patch("time.time", return_value=1000) as now:
            stale = ticket(457140)
            now.return_value = 1210
            fresh = ticket(3117820)
            for event in ("replace_during_write", "replace_on_read"):
                fs = MemoryFiles()
                fs.files[fs.final] = stale
                setattr(fs, event, fresh)
                with self.assertRaises(USBError):
                    await steam_usb.arm(fs, ticket(2868840))
                self.assertEqual(fs.files, {fs.final: fresh})
            fs = MemoryFiles()
            fs.files[fs.final] = stale
            fs.replace_on_read = fresh
            with patch.object(steam_usb, "container", fs.connect):
                await steam_usb.disarm(None, None, stale)
            self.assertEqual(fs.files, {fs.final: fresh})

    async def test_unrecognized_requests_are_not_deleted(self):
        with patch("time.time", return_value=1000) as now:
            valid = ticket(2868840)
            now.return_value = 1210
            for invalid in [b"short file", bytes(PLAN.size), valid + b"extra", b"\2" + valid[1:],
                            valid[:16] + bytes(32) + valid[48:]]:
                fs = MemoryFiles()
                fs.files[fs.final] = invalid
                with self.assertRaises(USBError):
                    await steam_usb.arm(fs, ticket(2868840))
                self.assertEqual(fs.files, {fs.final: invalid})


class USBTests(unittest.TestCase):
    def test_explicit_build(self):
        result = subprocess.run([sys.executable, "-B", ROOT / "Tools/Build/device.py", "--mac-steam-usb",
                                 "--windows-kit", "--fetch-only", "--offline"], capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertIn("诊断包", result.stderr.decode())

    @unittest.skipUnless(sys.platform == "darwin", "requires Apple Foundation")
    def test_consume_with_host_lock(self):
        with tempfile.TemporaryDirectory() as root:
            folder = Path(root)
            api.emit(folder / "DeckSteamExports.inc")
            exe = folder / "check"
            subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-DGLADIOS_MAC_STEAM_USB=1",
                            "-I", str(folder), "-I", str(ROOT / "Runtime/MacLab"),
                            str(ROOT / "Tests/MacLab/SteamRequest.m"), "-framework", "Foundation", "-o", str(exe)],
                           check=True, timeout=25)
            subprocess.run([str(exe), str(folder)], check=True, timeout=5)

    def test_manifest(self):
        fields = {"appid": 457140, "buildid": api.GAMES[457140][0], "StateFlags": 4,
                  "iDeckPlatform": "macos", "installdir": "Example Game", "LastOwner": "7" * 17}

        def sample(**overrides):
            return "\n".join(f'"{k}" "{v}"' for k, v in {**fields, **overrides}.items()).encode()
        self.assertEqual(steam_usb.manifest(sample(), 457140)[0], "Example Game")
        for k, v in (("appid", 1), ("buildid", 2), ("iDeckPlatform", "windows"), ("StateFlags", 8),
                     ("LastOwner", ""), ("installdir", "../bad"), ("installdir", "a\\b"),
                     ("installdir", "."), ("installdir", "/other")):
            with self.subTest(field=k, value=v), self.assertRaises(USBError):
                steam_usb.manifest(sample(**{k: v}), 457140)
        with self.assertRaises(USBError):
            steam_usb.manifest(sample() + b'\n"appid" "457140"', 457140)

    def test_self_license_result(self):
        method = "SteamAPI_ISteamUser_UserHasLicenseForApp"
        self.assertNotIn(method, api.CALLS)
        for app in (457140, 2868840, 3117820):
            s = Session(None, app, 0, lambda _: None)
            s.verified = s.initialized = True
            s.steam_id = 22
            ref = s.remember("steamuser", 12)
            s.interface = lambda *_: 12
            s.invoke = lambda *_: self.fail("unrelated query reached the SDK")
            for identity, game in ((0, app), (4, app), (22, 5)):
                with self.assertRaises(USBError):
                    s.buffered(method, [ref, identity, game, 0], b"")
            if app != 457140:
                with self.assertRaises(USBError):
                    s.buffered(method, [ref, 22, app, 0], b"")
                continue
            s.apps.add(100)  # Synthetic DLC returned by the fixture.
            for code in (0, 1, 2):
                def invoke(name, return_type, types, interface, who, product):
                    self.assertEqual((name, interface, who, product), (method, 12, 22, 100))
                    return code
                s.invoke = invoke
                self.assertEqual(s.buffered(method, [ref, 22, 100, 0], b""), (code, b""))
            s.invoke = lambda *_: 4
            with self.assertRaises(USBError):
                s.buffered(method, [ref, 22, 100, 0], b"")

    def test_launcher_state(self):
        off = b"[steam-cloud] off (setting)\n"
        steam_usb.launcher_ready(off, isolated=True)
        steam_usb.launcher_ready(b"[steam-cloud] sync\n", isolated=False)
        for other in (b"", b"[steam-cloud] sync\n", off+b"[steam-cloud] app=1\n",
                      off+b"[mac] starting app=1", off+b"[mac] preparing JIT", off+b"[steam-cloud] sync"):
            with self.assertRaises(USBError):
                steam_usb.launcher_ready(other, isolated=True)

    def test_typed_exports(self):
        self.assertEqual(len(api.METHODS), len(set(api.METHODS)))
        for name in api.METHODS:
            self.assertRegex(name, r"^Steam(API|Internal)_[A-Za-z0-9_]+$")
            self.assertNotRegex(name, "AuthSession|Ticket|SetAchievement|ClearAchievement|StoreStats|File(Read|Write)")
            if "RemoteStorage" in name:
                self.assertRegex(name, "(_v016|GetISteamRemoteStorage|IsCloudEnabledFor(App|Account))$")
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "table.inc"
            api.emit(path)
            text = path.read_text()
        self.assertEqual(re.findall(r'if \(!strcmp\(name, "(\w+)"\)\)', text), [*api.METHODS, *api.DISABLED])
        for name in api.DISABLED:
            self.assertNotIn(name, api.METHODS)
            body = text.split(f" usb_{name}(", 1)[1].split("}", 1)[0]
            self.assertNotIn("DeckUSB", body)
            self.assertIn("return false;" if api.DISABLED[name][0] == "b" else "return 0;", body)

    def test_read_only_stats(self):
        s = Session(None, 2868840, 0, lambda _: None)
        ref = s.remember("steamuserstats", 880)
        s.verified = True
        req = "SteamAPI_ISteamUserStats_RequestGlobalStats"
        with patch("steam_usb_host.time.monotonic", return_value=1):
            s.invoke = lambda *_: self.fail("unsupported request called the client")
            for days in (61, (1 << 64) - 1):
                with self.assertRaises(USBError):
                    s.dispatch(req, [ref, days, 0, 0], b"")
            for name in api.DISABLED:
                with self.assertRaises(USBError):
                    s.dispatch(name, [ref, 0, 0, 0], b"")
            s.invoke = lambda *_: 77
            self.assertEqual(s.dispatch(req, [ref, 60, 0, 0], b""), (77, b""))
            s.invoke = lambda *_: False
            for kind in ("Int64", "Double"):
                method = "SteamAPI_ISteamUserStats_GetGlobalStat" + kind
                self.assertEqual(s.dispatch(method, [ref, 0, 0, 0], b"count\0"), (False, b""))

    def test_bad_request_never_invokes_sdk(self):
        session = Session(None, 457140, 0, lambda _: None)
        session.invoke = lambda *_: self.fail("unexpected call")
        for name, scalar in [("SteamAPI_RestartAppIfNecessary", 123),
                             ("SteamAPI_Init", 1), ("SteamAPI_ManualDispatch_Init", 0), ("SteamAPI_GetHSteamUser", 0),
                             ("SteamAPI_Shutdown", 0), ("SteamAPI_ISteamUserStats_SetAchievement", 0)]:
            with self.subTest(name=name), self.assertRaises(USBError):
                session.dispatch(name, [scalar, 0, 0, 0], b"")
        with self.assertRaises(USBError):
            session.dispatch("SteamInternal_SteamAPI_Init", [0]*4, b"unterminated")

    def test_client_context_boundary(self):
        session = Session(None, 457140, 0, lambda _: None)
        session.invoke = lambda *_: self.fail("a mismatched handle reached the SDK")
        session.verified = True
        session.user, session.pipe = 8, 7
        token = session.remember("steamclient", 501)
        user = "SteamAPI_ISteamClient_GetISteamUser"
        utils = "SteamAPI_ISteamClient_GetISteamUtils"
        self.assertEqual(api.CALLS[user], "hhiis")
        self.assertEqual(api.CALLS[utils], "hhis")
        with patch("steam_usb_host.time.monotonic", return_value=1):
            for method, values, version in [
                    (user, [token, 9, 7, 0], b"SteamUser021"),
                    (user, [token, 8, 6, 0], b"SteamUser021"),
                    (user, [token, 8, 7, 0], b"SteamUtils010"),
                    (utils, [token, 6, 0, 0], b"SteamUtils010"),
                    (utils, [token, 7, 0, 0], b"SteamUser021")]:
                with self.subTest(name=method), self.assertRaises(USBError):
                    session.dispatch(method, values, version + b"\0")
        self.assertNotIn("SteamAPI_ISteamClient_CreateSteamPipe", api.CALLS)
        self.assertNotIn("SteamAPI_ISteamClient_ReleaseUser", api.CALLS)
        self.assertNotIn("SteamAPI_ISteamClient_SetLocalIPBinding", api.CALLS)

    def test_exact_game_interfaces(self):
        from steam_usb_host import SDK_INTERFACES
        self.assertEqual(set(SDK_INTERFACES), {457140, 2868840, 3117820})
        self.assertNotIn("SteamInternal_FindOrCreateGameServerInterface", api.METHODS)
        self.assertNotIn("SteamAPI_ISteamApps_GetLaunchCommandLine", api.METHODS)
        self.assertNotIn("SteamAPI_ISteamApps_GetLaunchQueryParam", api.METHODS)
        for app, versions in SDK_INTERFACES.items():
            self.assertEqual(len(versions), 28)
            self.assertFalse(any(b"SteamGameServer" in v for v in versions))
            for v in versions:
                self.assertTrue(interface_kind(v).startswith("steam"))
            s = Session(None, app, 0, lambda _: None)
            s.verified, s.user, s.pipe = True, 1, 2
            s.invoke = lambda *_: self.fail("unexpected SDK call")
            with patch("steam_usb_host.time.monotonic", return_value=1):
                for bad in (b"SteamClient017", b"SteamGameServer015", b"SteamUser020", b"SteamUser000"):
                    with self.assertRaises(USBError):
                        s.dispatch("SteamInternal_CreateInterface", [0]*4, bad + b"\0")
                with self.assertRaises(USBError):
                    s.dispatch("SteamAPI_SteamUGC_v021", [0]*4, b"")
                s.invoke = lambda *_: 654
                client = next(v for v in versions if v.startswith(b"SteamClient"))
                token, data = s.dispatch("SteamInternal_CreateInterface", [0]*4, client + b"\0")
                self.assertTrue(token)
                self.assertFalse(data)
                for name in ("SteamAPI_SteamApps_v008", "SteamAPI_SteamNetworkingUtils_SteamAPI_v004"):
                    self.assertTrue(s.dispatch(name, [0]*4, b"")[0])

    def test_callback_scope(self):
        s = Session(None, 457140, 0, lambda _: None)
        for code, payload in [(703, b"x"), (703, struct.pack("<QiI", 1, 100005, 20)),
                              (703, struct.pack("<QiI", 1, 1101, MAX_DATA)),
                              (703, struct.pack("<QiI", 1, 703, 16)), (9999, b"")]:
            self.assertFalse(s.accept_callback(code, payload))
            self.assertIsNone(s.outstanding)
        self.assertTrue(s.accept_callback(703, struct.pack("<QiI", 11, 1101, 20)))
        self.assertEqual(s.outstanding, (11, 1101, 20))
        s.verified, s.manual, s.pending, s.pipe = True, True, True, 2
        for values in [(2, 12, 20, 1101), (2, 11, 21, 1101), (2, 11, 20, 1102)]:
            with self.assertRaises(USBError):
                s.buffered("SteamAPI_ManualDispatch_GetAPICallResult", values, b"")
        s.steam_id = 17
        self.assertFalse(s.accept_callback(1101, b""))
        self.assertTrue(s.accept_callback(1101, struct.pack("<QiQ", s.app, 1, 17)))
        self.assertFalse(s.accept_callback(1101, struct.pack("<QiQ", s.app, 1, 18)))
        self.assertFalse(s.accept_callback(1101, struct.pack("<QiQ", 300, 1, 17)))
        self.assertFalse(s.accept_callback(1108, struct.pack("<Q", 15)))
        self.assertFalse(s.accept_callback(1005, struct.pack("<I", 301)))
        self.assertFalse(s.accept_callback(3401, bytes(280)))
        self.assertFalse(s.accept_callback(703, struct.pack("<QiI", 1, 1101, 19)))
        self.assertIsNone(s.outstanding)

    def test_only_current_results_cross_the_wire(self):
        import ctypes
        from steam_usb_host import CALLBACKS, RESULTS
        self.assertFalse(set(CALLBACKS).intersection({143, 163, 1103, 1309, 2101, 4701}))
        self.assertTrue(RESULTS.issubset(CALLBACKS))
        s = Session(None, 2868840, 0, lambda _: None)
        s.manual = s.verified = s.pending = True
        s.pipe, s.steam_id = 4, 101
        for ok, failure, game, player, allowed in [
                (False, False, s.app, 101, False), (True, True, s.app, 101, False),
                (True, False, 12, 101, False), (True, False, s.app, 202, False),
                (True, False, s.app, 101, True)]:
            body = struct.pack("<QiQ", game, 1, player)
            def request(name, result, types, pipe, handle, buffer, size, kind, failed):
                ctypes.memmove(buffer, body, len(body))
                ctypes.cast(failed, ctypes.POINTER(ctypes.c_bool))[0] = failure
                return ok
            s.invoke = request
            self.assertTrue(s.accept_callback(703, struct.pack("<QiI", 7, 1101, 20)))
            method = "SteamAPI_ManualDispatch_GetAPICallResult"
            result, data = s.buffered(method, [4, 7, 20, 1101], b"")
            self.assertEqual((result, data), (allowed, b"\0"+body if allowed else b"\1"+bytes(20)))
            with self.assertRaises(USBError):
                s.buffered(method, [4, 7, 20, 1101], b"")

    def test_workshop_reads_are_scoped(self):
        s = Session(None, 3117820, 0, lambda _: None)
        ref = s.remember("steamugc", 504)
        s.steam_id = 23
        s.invoke = lambda *_: self.fail("out-of-scope query reached desktop")
        name = "SteamAPI_ISteamUGC_CreateQueryUserUGCRequest"
        for account, kind, creator, consumer, page in [(42, 6, s.app, s.app, 1), (23, 1, s.app, s.app, 1),
                                                      (23, 6, 5, s.app, 1), (23, 6, 0, 5, 1),
                                                      (23, 6, 0, s.app, 0)]:
            body = struct.pack("<IiiiIII", account, kind, -1, 0, creator, consumer, page)
            status, payload = s.buffered(name, [ref, 0, 0, 0], body)
            self.assertEqual((status, payload), ((1 << 64) - 1, b""))
        self.assertFalse(s.queries)
        s.verified = True
        with patch("steam_usb_host.time.monotonic", return_value=1):
            for operation in ("SendQueryUGCRequest", "ReleaseQueryUGCRequest"):
                method = "SteamAPI_ISteamUGC_" + operation
                refused = s.dispatch(method, [ref, (1 << 64) - 1, 0, 0], b"")
                self.assertEqual(refused, (0, b""))
                with self.assertRaises(USBError):
                    s.dispatch(method, [ref, 50, 0, 0], b"")
            s.invoke = lambda *_: 11
            body = struct.pack("<IiiiIII", 23, 6, -1, 0, 0, s.app, 1)
            self.assertEqual(s.dispatch(name, [ref, 0, 0, 0], body), (11, b""))
            self.assertIn(11, s.queries)
            s.close()
            self.assertFalse(s.queries)
        self.assertNotIn("SteamAPI_ISteamUGC_DownloadItem", api.METHODS)
        self.assertNotIn("SteamAPI_ISteamUGC_SubscribeItem", api.METHODS)

    def test_scoped_subscriptions(self):
        s = Session(None, 2868840, 0, lambda _: None)
        ref = s.remember("steamugc", 510)
        s.verified = True
        get = "SteamAPI_ISteamUGC_GetSubscribedItems"
        state = "SteamAPI_ISteamUGC_GetItemState"
        s.invoke = lambda *_: self.fail("invalid Workshop request reached the client")
        for bad in [[ref, MAX_DATA // 8 + 1, 0, 0], [ref, 1, 1, 0], [ref, 1, 0, 1]]:
            with self.assertRaises(USBError):
                s.buffered(get, bad, b"")

        def invoke(name, result, types, obj, *args):
            self.assertEqual(obj, 510)
            if name == state:
                self.assertEqual(args, (444,))
                return 5
            self.assertEqual(name, get)
            items, count = args
            self.assertGreaterEqual(len(items), count)
            if count == 0:
                return 0
            items[0] = 444
            return 1
        s.invoke = invoke
        with patch("steam_usb_host.time.monotonic", return_value=1):
            self.assertEqual(s.dispatch(get, [ref, 10, 0, 0], b""), (1, struct.pack("<Q", 444)))
            self.assertEqual(s.dispatch(state, [ref, 444, 0, 0], b""), (5, b""))
            with self.assertRaises(USBError):
                s.dispatch(state, [ref, 999, 0, 0], b"")
            self.assertEqual(s.dispatch(get, [ref, 0, 0, 0], b""), (0, b""))
            self.assertFalse(s.subscriptions)
            s.invoke = lambda *_: 17
            with self.assertRaises(USBError):
                s.dispatch(get, [ref, 16, 0, 0], b"")

    def test_action_handles(self):
        s = Session(None, 2868840, 0, lambda _: None)
        ref = s.remember("steaminput", 520)
        s.verified = True
        def invoke(name, result, types, *args):
            self.assertEqual(args, (520, b"Jump"))
            return 0x1122_3344_5566_7788
        s.invoke = invoke
        with patch("steam_usb_host.time.monotonic", return_value=1):
            for action in ("ActionSet", "AnalogAction", "DigitalAction"):
                name = "SteamAPI_ISteamInput_Get" + action + "Handle"
                self.assertEqual(api.CALLS[name], "qhs")
                self.assertEqual(s.dispatch(name, [ref, 0, 0, 0], b"Jump\0"), (0x1122_3344_5566_7788, b""))
                for invalid in (b"\0", b"A" * 256 + b"\0", b"a\0b\0"):
                    with self.assertRaises(USBError):
                        s.dispatch(name, [ref, 0, 0, 0], invalid)

    def test_action_set_stays_with_live_controller(self):
        s = Session(None, 457140, 0, lambda _: None)
        s.verified = True
        ref = s.remember("steaminput", 51)
        action = "SteamAPI_ISteamInput_ActivateActionSet"
        calls = []
        def invoke(name, result, types, *args):
            if name.endswith("_GetActionSetHandle"):
                return 8
            if name.endswith("_GetConnectedControllers"):
                args[1][0] = 99
                return 1
            if name == action:
                calls.append(args)
                return None
            return True
        s.invoke = invoke
        with patch("steam_usb_host.time.monotonic", return_value=1):
            with self.assertRaises(USBError):
                s.dispatch(action, [ref, 99, 8, 0], b"")
            s.dispatch("SteamAPI_ISteamInput_Init", [ref, 0, 0, 0], b"")
            s.dispatch("SteamAPI_ISteamInput_GetActionSetHandle", [ref, 0, 0, 0], b"Menu\0")
            s.dispatch(action, [ref, (1 << 64)-1, 8, 0], b"")
            self.assertFalse(calls)
            s.dispatch("SteamAPI_ISteamInput_GetConnectedControllers", [ref, 0, 0, 0], b"")
            for bad in ([ref, 111, 8, 0], [ref, 99, 1, 0]):
                with self.assertRaises(USBError):
                    s.dispatch(action, bad, b"")
            s.dispatch(action, [ref, (1 << 64)-1, 8, 0], b"")
            self.assertEqual(calls, [(51, 99, 8)])
            s.dispatch("SteamAPI_ISteamInput_Shutdown", [ref, 0, 0, 0], b"")
            self.assertFalse(s.connected)
            self.assertFalse(s.action_sets)
            with self.assertRaises(USBError):
                s.dispatch(action, [ref, 99, 8, 0], b"")

    def test_action_set_never_expands_to_new_or_disconnected_controllers(self):
        s = Session(None, 457140, 0, lambda _: None)
        s.verified = s.initialized = True
        s.input = 25
        ref = s.remember("steaminput", s.input)
        other = s.remember("steaminput", 51)
        s.action_sets = {7}
        activated = []
        live = [10, 11]
        def invoke(name, result, types, obj, *args):
            self.assertEqual(obj, 25)
            if name.endswith("_GetConnectedControllers"):
                for i, number in enumerate(live):
                    args[0][i] = number
                return len(live)
            self.assertEqual(name, "SteamAPI_ISteamInput_ActivateActionSet")
            activated.append(args)
        s.invoke = invoke
        action = "SteamAPI_ISteamInput_ActivateActionSet"
        with patch("steam_usb_host.time.monotonic", return_value=1):
            count, raw = s.dispatch("SteamAPI_ISteamInput_GetConnectedControllers", [ref, 0, 0, 0], b"")
            self.assertEqual((count, raw), (2, struct.pack("<QQ", 10, 11)))
            live[:] = [11, 12]
            s.dispatch(action, [ref, (1 << 64)-1, 7, 0], b"")
            self.assertEqual(activated, [(11, 7)])
            for bad in ([ref, 10, 7, 0], [ref, 12, 7, 0], [other, 11, 7, 0], [ref, 11, 7, 1]):
                with self.assertRaises(USBError):
                    s.dispatch(action, bad, b"")
            live[:] = []
            s.dispatch(action, [ref, 11, 7, 0], b"")
            self.assertEqual(activated, [(11, 7)])
            self.assertFalse(s.connected)
            s.app = 2868840
            with self.assertRaises(USBError):
                s.dispatch(action, [ref, (1 << 64)-1, 7, 0], b"")

    def test_offline_controller_and_license_rejections(self):
        s = Session(None, 457140, 0, lambda _: None)
        s.invoke = lambda *_: self.fail("unexpected client call")
        s.initialized = s.verified = True
        s.steam_id = 22
        ref = s.remember("steamuser", 12)
        s.interface = lambda *_: 25
        s.input = 15
        pad = s.remember("steaminput", 15)
        with patch("steam_usb_host.time.monotonic", return_value=1):
            for name in ("GetAuthSessionTicket", "BeginAuthSession", "EndAuthSession", "CancelAuthTicket"):
                op = "SteamAPI_ISteamUser_" + name
                self.assertNotIn(op, api.METHODS)
                with self.assertRaises(USBError):
                    s.dispatch(op, [ref, 0, 0, 0], b"")
            req = "SteamAPI_ISteamUser_UserHasLicenseForApp"
            for args, payload in (([ref, 22, 457140, 0], b""), ([pad, 22, 457140, 0], b""),
                                  ([ref, 22, 457140, 1], b""), ([ref, 22, 457140, 0], b"x")):
                with self.assertRaises(USBError):
                    s.dispatch(req, args, payload)
            for device, key in ((0, 1), (1, 0)):
                result = s.dispatch("SteamAPI_ISteamInput_ActivateActionSet", [pad, device, key, 0], b"")
                self.assertEqual(result, (0, b""))

    def test_invalid_transport(self):
        for packet in (REQUEST.pack(65535, 0, 0, 0, 0, 0), REQUEST.pack(1, MAX_DATA+1, 0, 0, 0, 0),
                       b"short", REQUEST.pack(0, 4, 0, 0, 0, 0) + b"bad\0"):
            with self.subTest(size=len(packet)):
                session = Session(None, 457140, 0, lambda _: None)
                a, b = socket.socketpair()
                with a, b:
                    a.sendall(packet)
                    a.shutdown(socket.SHUT_WR)
                    with self.assertRaises(USBError):
                        session.serve(b)

    def test_hello(self):
        plan = ticket(457140)
        _, app, _, expires, digest, key = PLAN.unpack(plan)
        self.assertEqual(digest.hex(), api.GAMES[app][1])
        self.assertNotEqual(plan, ticket(app))
        nonce = bytes(range(32))
        hello = nonce + hmac.digest(key, plan[:48] + api.FINGERPRINT + nonce, hashlib.sha256)
        a, b = socket.socketpair()
        with a, b:
            a.sendall(hello)
            handshake(b, plan)
            self.assertEqual(receive(a, 32), hmac.digest(key, hello, hashlib.sha256))
            a.sendall(hello)
            with self.assertRaises(USBError):
                handshake(b, ticket(app))
            with patch("steam_usb_host.time.time", return_value=expires + 1), self.assertRaises(USBError):
                handshake(b, plan)

    def test_references(self):
        s = Session(None, 457140, 0, lambda _: None)
        name = "SteamAPI_ISteamApps_BIsSubscribed"
        ref = s.remember("steamapps", 500)
        self.assertNotEqual(ref, 500)
        self.assertEqual(s.remember("steamapps", 500), ref)
        self.assertEqual(s.lookup(name, ref), 500)
        with self.assertRaises(USBError):
            s.lookup("SteamAPI_ISteamUser_GetSteamID", ref)
        s.close()
        with self.assertRaises(USBError):
            s.lookup(name, ref)

    def test_strings(self):
        self.assertEqual(text_args(b"a\0b\0", 2), [b"a", b"b"])
        for data in (b"a\0", b"a\0b", b"a\0b\0c\0", b"a\0" + b"x" * 1024 + b"\0"):
            with self.assertRaises(USBError):
                text_args(data, 2)
        self.assertEqual(interface_kind(b"SteamUser021"), "steamuser")
        self.assertEqual(interface_kind(b"STEAMAPPS_INTERFACE_VERSION008"), "steamapps")
        with self.assertRaises(USBError):
            interface_kind(b"invalid")


if __name__ == "__main__":
    unittest.main()
