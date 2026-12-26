"""Offline fixtures only. No device, pairing record or user log is needed."""
import contextlib
import io
import json
import logging
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, MagicMock, patch


SKILL = Path(__file__).resolve().parents[2] / "Tools/Deploy/gladios-deploy"
sys.path.insert(0, str(SKILL / "scripts"))
import jit_check as jit


def entry(msg, level="INFO"):
    return f"[09:31:20.008] [{level}] {msg}\n".encode()


ROUTE = entry("[jit-loopback] reachable in 1 ms (vpn-interface=1, wg-loopback=1, PRIVATE)")
START = entry("[jit-helper] enable: started PRIVATE as pid 987654")
ATTACHED = entry("JIT enabled and debugger attached.", "OK")


class Events(unittest.TestCase):
    def test_attached_before_helper_exits(self):
        data = entry("[bcd-settings] JIT method=builtIn") + ROUTE + START + ATTACHED
        result = jit.summarize(data)
        self.assertEqual(result, dict(scope="recent-events", method="builtIn", helper="started",
                                      jitEvidence="attached", loopback="reachable", next="confirm-in-app"))
        self.assertNotIn("PRIVATE", json.dumps(result))
        self.assertEqual(jit.summarize(data + entry("[jit-helper] enable: finished success=1"))["jitEvidence"],
                         "attached")
        result = jit.summarize(entry("JIT enabled: CS_DEBUGGED is set and PRIVATE", "OK"))
        self.assertEqual(result["jitEvidence"], "enabled")

    def test_method_and_connection_are_not_attachment(self):
        for event, action in [
            (entry("[bcd-settings] JIT method=stikDebug"), "check-method"),
            (entry("[bcd-settings] JIT loopback reachable=0 (PRIVATE)"), "check-connection"),
            (entry("[bcd-settings] JIT loopback reachable=1 (PRIVATE)"), "check-jit"),
            (entry("[jit-loopback] unreachable in 20 ms (vpn-interface=1, PRIVATE)"), "check-connection"),
            (entry("[jit-loopback] after the shortcut: reachable after 1.0 s (PRIVATE)"), "check-jit"),
            (START, "check-helper"),
            (START + entry("[jit-helper] enable: finished success=1"), "check-helper"),
            (entry("[jit-helper] enable: finished success=0"), "check-helper"),
            (entry("[jit-built-in] PRIVATE", "ERR"), "check-helper"),
            (entry("[jit-wg] setting on=0"), "read-in-app"),
            (entry("[jit-wg] stopped"), "read-in-app"),
            (entry("[jit-helper] reset: started"), "read-in-app"),
            (entry("[jit-debugger] a debugger attached and left"), "read-in-app"),
        ]:
            with self.subTest(action=action, event=event):
                result = jit.summarize(ATTACHED + event)
                self.assertEqual(result["jitEvidence"], "unknown")
                self.assertEqual(result["next"], action)

    def test_free_text_is_never_returned_or_accepted_as_evidence(self):
        for data in [b"PRIVATE " + ATTACHED, entry("JIT enabled and debugger attached.", "ERR"),
                     entry("PRIVATE JIT enabled and debugger attached.", "OK"),
                     entry("[bcd-settings] JIT method=PRIVATE"),
                     entry("JIT enabled and debugger attached. PRIVATE", "OK"),
                     b"\xff\x00\n", b""]:
            result = jit.summarize(data)
            self.assertNotIn("PRIVATE", json.dumps(result))
            self.assertEqual(result["next"], "read-in-app")


class USB(unittest.IsolatedAsyncioTestCase):
    async def test_bounded_documents_read_discards_partial_lines(self):
        box = AsyncMock()
        box.stat.return_value = {"st_ifmt": "S_IFREG", "st_size": str(jit.LIMIT + 19)}
        box.fopen.return_value = 17
        box.fread.return_value = b"PRIVATE\n" + ROUTE + ATTACHED.rstrip()
        result = jit.summarize(await jit.read_tail(box))
        self.assertEqual(result["next"], "check-jit")
        box.fopen.assert_awaited_once_with("/Documents/bcd-log.txt", "r")
        box.fseek.assert_awaited_once_with(17, 19)
        box.fread.assert_awaited_once_with(17, jit.LIMIT)
        box.fclose.assert_awaited_once_with(17)
        box.fread.side_effect = OSError("PRIVATE")
        with self.assertRaises(OSError):
            await jit.read_tail(box)
        self.assertEqual(box.fclose.await_count, 2)

    async def test_refuse_links_or_empty_files(self):
        for mode, size in (("S_IFLNK", 15), ("S_IFDIR", 15), ("S_IFREG", 0)):
            box = AsyncMock()
            box.stat.return_value = {"st_ifmt": mode, "st_size": size}
            self.assertFalse(await jit.read_tail(box))
            box.fopen.assert_not_called()

    async def test_only_one_trusted_device_and_one_ideck(self):
        link = SimpleNamespace(serial="PRIVATE", connection_type="USB")
        wifi = SimpleNamespace(serial="PRIVATE", connection_type="Network")
        devices, connect, inventory, access = AsyncMock(), AsyncMock(), MagicMock(), AsyncMock()
        client = connect.return_value.__aenter__.return_value
        lookup = AsyncMock()
        inventory.return_value.__aenter__.return_value.lookup = lookup
        app = dict(CFBundleDisplayName="GLaDiOS", CFBundleExecutable="Madeira", IDeckBuild="fixture")
        with patch.dict(sys.modules, {
            "pymobiledevice3.usbmux": SimpleNamespace(list_devices=devices),
            "pymobiledevice3.lockdown": SimpleNamespace(create_using_usbmux=connect),
            "pymobiledevice3.services.installation_proxy": SimpleNamespace(InstallationProxyService=inventory),
            "pymobiledevice3.services.house_arrest": SimpleNamespace(HouseArrestService=SimpleNamespace(create=access)),
        }):
            for links in ([], [wifi], [link, SimpleNamespace(serial="OTHER", connection_type="USB")]):
                devices.return_value = links
                self.assertEqual(await jit.inspect_usb(), {"next": "single-usb"})
            connect.assert_not_called()
            devices.return_value = [link, wifi]
            client.paired = False
            self.assertEqual(await jit.inspect_usb(), {"next": "trust-on-device"})
            connect.assert_awaited_once_with(serial="PRIVATE", connection_type="USB", autopair=False)
            inventory.assert_not_called()
            client.paired = True
            for apps in ({}, {"one.app": app, "two.app": app}, {"one.app": dict(app, IDeckBuild="")},
                         {"one.app": dict(app, CFBundleExecutable="other")}, {"../other": app}):
                lookup.return_value = apps
                self.assertEqual(await jit.inspect_usb(), {"next": "check-install"})
            access.assert_not_called()
            lookup.return_value = {"one.app": app, "other.app": {"CFBundleDisplayName": "Other"}}
            with patch.object(jit, "read_tail", AsyncMock(return_value=ROUTE + START + ATTACHED)):
                self.assertEqual((await jit.inspect_usb())["jitEvidence"], "attached")
            access.assert_awaited_once_with(client, "one.app", documents_only=True)


class Output(unittest.TestCase):
    def test_sanitize_exceptions(self):
        for error, action in ((ImportError("PRIVATE"), "usb-dependency"), (OSError("PRIVATE"), "read-in-app")):
            output = io.StringIO()
            with contextlib.redirect_stderr(output), contextlib.redirect_stdout(output), \
                    patch.object(jit, "inspect_usb", AsyncMock(side_effect=error)), patch.object(logging, "disable"):
                self.assertEqual(jit.check(), {"next": action})
            self.assertEqual(output.getvalue(), "")
