"""Synthetic archives, fixtures and USB endpoints only. No credentials or real device."""

import asyncio
import contextlib
import hashlib
import io
import json
import os
import plistlib
import re
import stat
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Deploy/gladios-deploy/scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))

import deploy as d
import device_check as dc
import universal
import app_version
import windows_sign as win
from test_device import CHECK, REPORT, TARGET

ROOT = "Payload/Madeira.app/"
HELPERS = set(d.EXTENSIONS) - {d.TUNNEL}
FULL = dict(REPORT, jitHelper=True, memoryHost=True, packetTunnel=True, manual=True)
HOST = "org.example.ideck"


def fake_ipa(path, *, omit=None, extra="", base=d.BASE, bad_plugin=False, mixed=False, request_memory=False,
             release=False):
    with zipfile.ZipFile(path, "w") as z:

        def bundle(folder, exe, suffix, minimum):
            info = {
                "CFBundleIdentifier": base + suffix,
                "CFBundleExecutable": exe,
                "CFBundleDisplayName": "GLaDiOS",
                "CFBundleVersion": "1023",
                "MinimumOSVersion": minimum,
                "IDeckBuild": "iu",
                "IDeckManagedJIT": False,
            }
            if release:
                info[app_version.SHORT] = "0.1.1023"
                app_version.stamp(info)
            if request_memory and not suffix:
                info["IDeckSigningRequest"] = d.PERSONAL_REQUEST
            z.writestr(folder + "Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
            binary = zipfile.ZipInfo(folder + exe)
            binary.create_system = 3
            binary.external_attr = (stat.S_IFREG | 0o755) << 16
            z.writestr(binary, b"executable placeholder", compress_type=zipfile.ZIP_DEFLATED)

        bundle(ROOT, "Madeira", "", "18.0")
        if mixed:
            z.writestr("GLaDiOSKit/example.txt", "invalid ordering")
        original = zipfile.ZipInfo(ROOT + "中文/说明.txt")
        original.create_system = 3
        original.external_attr = (stat.S_IFREG | 0o440) << 16
        z.writestr(original, b"fixture data")
        for plugin in sorted(HELPERS - {omit}):
            suffix = ".Wrong" if bad_plugin else d.EXTENSIONS[plugin]
            bundle(
                ROOT + "PlugIns/" + plugin + "/",
                plugin.split(".")[0],
                suffix,
                "26.0" if suffix == ".JITHelper" else "17.0",
            )
        if extra:
            z.writestr(extra, "extra content")
        bundle("GLaDiOSKit/Optional/" + d.TUNNEL + "/", "IDeckJITTunnel", ".IDeckJIT", "18.0")
        z.writestr("GLaDiOSKit/gladios-deploy/scripts/ignored.py", "raise AssertionError")
    return d.digest(path)


def invoke(*args):
    with (
        patch.object(sys, "argv", ["deploy.py", *map(str, args)]),
        contextlib.redirect_stdout(io.StringIO()) as output,
    ):
        d.main()
        return json.loads(output.getvalue())


class PrepareTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.source = self.dir / "通用 GLaDiOS.ipa"
        self.out = self.dir / "local" / "待签 GLaDiOS.ipa"
        self.checksum = fake_ipa(self.source)

    def prepare(self, *args, sha=None):
        return invoke(
            "prepare", "--source", self.source, "--sha256", sha or self.checksum, "--out", self.out, *args
        )

    def test_offline_projection_is_lossless_never_runs_tools_or_contacts_devices(self):
        with (
            patch.object(dc, "connected", side_effect=AssertionError),
            patch.object(d, "unpack", side_effect=AssertionError),
            patch.object(d, "call", side_effect=AssertionError),
            patch.object(win, "command", side_effect=AssertionError),
        ):
            report = self.prepare("--offline", sha=self.checksum.upper())
        self.assertFalse(report["deviceChecked"] or report["installed"] or report["signed"])
        self.assertEqual(report["transport"], "companion")
        self.assertEqual(report["extensions"], 2)
        self.assertEqual(report["appIDs"], 3)
        self.assertEqual(report["minimumOS"], "18.0")
        self.assertEqual(report["allHelpersMinimumOS"], "26.0.0")
        self.assertEqual(report["preparedSHA256"], d.digest(self.out))
        self.assertEqual(self.checksum, d.digest(self.source))
        with zipfile.ZipFile(self.source) as source, zipfile.ZipFile(self.out) as out:
            expected = [n for n in source.namelist() if n.startswith(ROOT)]
            self.assertEqual(expected, out.namelist())
            for key in expected:
                self.assertEqual(source.read(key), out.read(key))
                self.assertEqual(source.getinfo(key).external_attr, out.getinfo(key).external_attr)
        with self.assertRaises(dc.Problem):
            self.prepare("--offline")
        self.assertEqual(report["preparedSHA256"], d.digest(self.out))

    def test_product_version_survives_windows_preparation_and_repackaging(self):
        # Build a prerelease, then prepare it from a checkout with a different VERSION.
        with patch.dict(app_version.MANAGER, read_version=lambda: "4.7.11-rc.2"):
            sha = fake_ipa(self.source, release=True)
            with zipfile.ZipFile(self.source) as ipa:
                app_version.check_package(ipa, d.EXTENSIONS, d.KIT, d.TUNNEL)
        guide = self.dir / "guide.html"
        universal.windows_assistant(self.source, sha, guide)
        page = guide.read_text()
        self.assertIn('"version": "v4.7.11-rc.2"', page)
        self.assertIn('"build": "1023-local-iu"', page)
        self.assertIn(sha, page)
        self.prepare("--offline", sha=sha)
        with zipfile.ZipFile(self.out) as prepared:
            for name in (ROOT, *(ROOT + "PlugIns/" + plugin + "/" for plugin in HELPERS)):
                info = plistlib.loads(prepared.read(name + "Info.plist"))
                self.assertEqual(info["CFBundleShortVersionString"], "4.7.11")
                self.assertEqual(info["CFBundleVersion"], "1023")
                self.assertEqual(info["IDeckBuild"], "iu")
            host = plistlib.loads(prepared.read(ROOT + "Info.plist"))
            self.assertEqual(host["GLaDiOSReleaseVersion"], "4.7.11-rc.2")
            self.assertEqual(host["GLaDiOSUpstreamVersion"], "0.1.1023")

    def test_app_and_each_extension_require_the_current_short_version(self):
        fake_ipa(self.source, release=True)
        with zipfile.ZipFile(self.source) as ipa:
            files = {name: ipa.read(name) for name in ipa.namelist() if name.endswith("/Info.plist")}
        self.assertEqual(len(files), 4)
        self.assertEqual(plistlib.loads(files[ROOT + "Info.plist"])["GLaDiOSReleaseVersion"],
                         (universal.ROOT / "VERSION").read_text().strip())
        for name, contents in files.items():
            with self.subTest(name=name):
                archive = unittest.mock.Mock()
                invalid = plistlib.dumps({**plistlib.loads(contents), "CFBundleShortVersionString": "old"})
                archive.read.side_effect = {**files, name: invalid}.__getitem__
                with self.assertRaises(ValueError):
                    app_version.check_package(archive, d.EXTENSIONS, d.KIT, d.TUNNEL)

    def test_wrong_digest_no_output(self):
        with self.assertRaises(dc.Problem):
            self.prepare("--offline", sha="0" * 64)
        self.assertFalse(self.out.exists())

    def test_offline_logo_uses_the_icon_composer_palette(self):
        document = universal.ROOT / "Assets/AppIcon.icon/icon.json"
        fills = json.loads(document.read_text(encoding="utf-8"))["fill-specializations"]
        expected = []
        for appearance in (None, "dark"):
            fill = next(item["value"] for item in fills if item.get("appearance") == appearance)
            for color in fill["linear-gradient"]:
                space, values = color.split(":")
                self.assertEqual(space, "extended-srgb")
                rgb = (round(float(v) * 255) for v in values.split(",")[:3])
                expected.append("#" + bytes(rgb).hex())
        assistant = (universal.SKILL / "Windows.html").read_text(encoding="utf-8")
        actual = re.findall(r"#tile stop:(?:first|last)-child\s*\{\s*stop-color:\s*(#[a-fA-F0-9]{6})", assistant)
        self.assertEqual([s.lower() for s in actual], expected)

    def test_windows_download_is_self_contained_and_pinned_to_one_ipa(self):
        with zipfile.ZipFile(self.source, "a") as src:
            for name in universal.SKILL_FILES:
                src.write(universal.SKILL / name, "GLaDiOSKit/gladios-deploy/" + name)
        sha = d.digest(self.source)
        guide, kit = self.dir / "helper.html", self.dir / "Windows.zip"
        universal.windows_assistant(self.source, sha, guide)
        universal.windows_kit(self.source, sha, guide, kit)
        with zipfile.ZipFile(kit) as z:
            self.assertEqual([n for n in z.namelist() if n.endswith(".ipa")], ["GLaDiOS.ipa"])
            self.assertEqual(self.source.read_bytes(), z.read("GLaDiOS.ipa"))
            self.assertEqual(z.getinfo("GLaDiOS.ipa").compress_type, zipfile.ZIP_STORED)
            self.assertIn(sha, z.read("1-Start-Here.Windows.html").decode())
            self.assertIn(sha, z.read("AGENTS.md").decode())
            self.assertIn("references/jit.md", z.read("AGENTS.md").decode())
            self.assertTrue({"references/jit.md", "scripts/jit_check.py"}.issubset(universal.SKILL_FILES))
            self.assertIn("AmneziaWG", z.read("1-Start-Here.Windows.html").decode())
            self.assertEqual(len(z.namelist()), len(universal.SKILL_FILES) + 3)
            for name in universal.SKILL_FILES:
                deployed = z.read(".agents/skills/gladios-deploy/" + name)
                self.assertEqual(deployed, (universal.SKILL / name).read_bytes())
        with self.assertRaises(FileExistsError):
            universal.windows_kit(self.source, sha, guide, kit)

    def test_windows_download_rejects_mismatched_guide_or_skill(self):
        guide, kit = self.dir / "helper.html", self.dir / "Windows.zip"
        guide.write_text("wrong release", encoding="utf-8")
        with self.assertRaisesRegex(dc.Problem, "same build"):
            universal.windows_kit(self.source, self.checksum, guide, kit)
        with zipfile.ZipFile(self.source, "a") as src:
            src.writestr("GLaDiOSKit/gladios-deploy/SKILL.md", "wrong version")
        sha = d.digest(self.source)
        guide.write_text(sha, encoding="utf-8")
        with self.assertRaisesRegex(dc.Problem, "skill version"):
            universal.windows_kit(self.source, sha, guide, kit)
        self.assertFalse(kit.exists())

    def test_incomplete_or_wrong_archive_is_never_exported(self):
        for options in [
            {"omit": "MadeiraJITHelper.appex"},
            {"omit": "MadeiraMemoryHost.appex"},
            {"extra": ROOT + "embedded.mobileprovision"},
            {"extra": "Payload/Other.app/Info.plist"},
            {"extra": ROOT + "PlugIns/Unexpected.appex/Info.plist"},
            {"bad_plugin": True},
            {"base": "com.example.other"},
            {"mixed": True},
            {"extra": ROOT + "madeira"},
            {"extra": ROOT + "bad/../path"},
            {"extra": ROOT + "con.txt"},
            {"extra": ROOT + "x:y"},
            {"extra": ROOT + "bad. /name"},
        ]:
            with self.subTest(options=options), self.assertRaises(dc.Problem):
                self.prepare("--offline", sha=fake_ipa(self.source, **options))
            self.assertFalse(self.out.exists())

    def test_never_misrepresents_offline_as_upgrade(self):
        for options in [("--upgrade",), ("--device", "other"), ("--bundle", HOST)]:
            with self.assertRaises(dc.Problem):
                self.prepare("--offline", *options)

    def test_connected_checks_helper_os_and_space(self):
        old = dc.Target("target", "device", "iPhone", "18.1", "wired", True, "enabled")
        with (
            patch.object(dc, "connected", return_value=[old]),
            patch.object(dc, "inspect_device", return_value=dc.Snapshot(old, [], available=0)) as inspect,
        ):
            with self.assertRaises(dc.Problem):
                self.prepare()
            inspect.return_value = dc.Snapshot(old, [], available=1024 << 20)
            report = self.prepare()
            self.assertTrue(report["deviceChecked"])
            self.assertFalse(report["helpersMeetOS"])

    def test_never_replace_embedded_or_active_or_unconfirmed_install(self):
        app = dc.Installed(HOST, "GLaDiOS", "ir", {d.VPN: [d.PACKET]}, True)
        with (
            patch.object(dc, "connected", return_value=[TARGET]),
            patch.object(dc, "inspect_device", return_value=dc.Snapshot(TARGET, [app])),
            patch.object(dc, "paired_request", side_effect=dc.Problem("busy")) as idle,
        ):
            for options in [(), ("--upgrade", "--allow-reduced")]:
                with self.assertRaises(dc.Problem):
                    self.prepare(*options)
            app.embedded = False
            app.entitlements = {d.MEMORY[0]: True}
            with self.assertRaises(dc.Problem):
                self.prepare("--upgrade")
            idle.assert_not_called()
            with self.assertRaisesRegex(dc.Problem, "busy"):
                self.prepare("--upgrade", "--allow-reduced")
            idle.side_effect = None
            report = self.prepare("--upgrade", "--allow-reduced")
            self.assertTrue(report["originalSignerRequired"])
            self.assertNotIn(HOST, str(report))

    def test_signed_zip_preserves_executable_bits_including_optional_plugin(self):
        stage = self.dir / "stage"
        stage.mkdir()
        app = d.extract(self.source, stage, True)
        (app / "embedded.mobileprovision").write_bytes(b"test")
        d.zip_payload(self.source, stage)
        with zipfile.ZipFile(stage / "local.ipa") as out:
            for key in (ROOT + "Madeira", ROOT + "PlugIns/" + d.TUNNEL + "/IDeckJITTunnel"):
                self.assertEqual((out.getinfo(key).external_attr >> 16) & 0o777, 0o755)
            self.assertEqual((out.getinfo(ROOT + "中文/说明.txt").external_attr >> 16) & 0o777, 0o440)
            self.assertTrue(all(n.startswith(ROOT) for n in out.namelist()))


class WindowsSigningTests(unittest.TestCase):
    def test_scopes_use_windows_separators_for_every_plugin(self):
        app = Path("work/Payload/Madeira.app")
        targets = {app / "PlugIns" / name: Path(f"{i}.plist") for i, name in enumerate(d.EXTENSIONS)}
        targets[app] = Path("host.plist")
        args = win.sign_command(Path("rcodesign.exe"), app, "3" * 40, targets)
        for i, plugin in enumerate(d.EXTENSIONS):
            self.assertIn("PlugIns\\" + plugin + ":" + str(i) + ".plist", args)
        self.assertIn("host.plist", args)
        self.assertEqual(args[args.index("--windows-store-name") + 1], "user")
        self.assertFalse(any("password" in str(arg) or "p12" in str(arg) for arg in args))

    def test_tool_install_is_explicit_and_pinned(self):
        fake = io.BytesIO()
        with zipfile.ZipFile(fake, "w") as z:
            z.writestr(win.RELEASE + "/rcodesign.exe", b"test")
            z.writestr("../unexpected", "test")
        data = fake.getvalue()
        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.dict(os.environ, {"LOCALAPPDATA": tmp}),
            patch("urllib.request.urlopen", side_effect=lambda *a, **kw: io.BytesIO(data)) as download,
        ):
            with self.assertRaises(dc.Problem):
                win.install_tool()
            with patch.object(win, "ARCHIVE_SHA256", hashlib.sha256(data).hexdigest()):
                with self.assertRaises(dc.Problem):
                    win.install_tool()
                with patch.object(win, "SIGNER_SHA256", hashlib.sha256(b"test").hexdigest()):
                    win.install_tool()
                    win.install_tool()
                    self.assertEqual(download.call_count, 3)
                    self.assertEqual(win.signer().read_bytes(), b"test")
                    self.assertEqual(len([x for x in Path(tmp).rglob("*") if x.is_file()]), 1)
            with self.assertRaises(dc.Problem):
                win.signer()

    def test_signer_success_with_missing_or_wrong_entitlements_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp) / "Payload/Madeira.app"
            for grants, cert in [({}, "1" * 40), ({"get-task-allow": True}, "2" * 40)]:
                with (
                    patch.object(win, "signer", return_value=Path("rcodesign.exe")),
                    patch.object(win, "command", return_value=b""),
                    patch.object(win, "signed", return_value=(grants, cert)),
                    self.assertRaises(dc.Problem),
                ):
                    win.sign(app, "1" * 40, {app: {"get-task-allow": True}})

    def test_discovery_never_uses_macos_or_exports_keys(self):
        with (
            patch.object(d, "WINDOWS", True),
            patch.object(d, "call", side_effect=AssertionError),
            patch.object(win, "identities", return_value=frozenset()),
            self.assertRaisesRegex(dc.Problem, "prepare"),
        ):
            d.discover([], HOST, "fixture")

    def test_wrong_app_extension_signing_identity_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "fixture.ipa"
            fake_ipa(src)
            app = d.extract(src, Path(tmp) / "stage", False)
            for item in [app, *(app / "PlugIns").glob("*.appex")]:
                path = item / "Info.plist"
                data = d.read(path)
                data["CFBundleIdentifier"] = data["CFBundleIdentifier"].replace(d.BASE, HOST)
                d.save(path, data)
            profile = SimpleNamespace(
                match=lambda bid: True, team="team", prefix="prefix", grants=lambda *a, **k: {}
            )
            with (
                patch.object(d, "WINDOWS", True),
                patch.object(win, "signed", side_effect=[({}, "1" * 40), ({}, "2" * 40)]),
                patch.object(win, "profile", return_value={}),
                patch.object(d.Profile, "from_payload", return_value=profile),
                self.assertRaisesRegex(dc.Problem, "证书不同"),
            ):
                d.prepared(app, TARGET, HOST)


class USBTests(unittest.TestCase):
    def test_apple_usb_only_and_no_implicit_trust(self):
        class Device:
            product_type = "iPad11,3"
            product_version = "27.1"
            paired = True

            async def __aenter__(self):
                return self

            async def __aexit__(self, *args):
                return None

            async def get_value(self, **kwargs):
                return True

        links = [SimpleNamespace(serial="secret", connection_type=k) for k in ("Network", "USB", "USB")]
        create = AsyncMock(return_value=Device())
        modules = {
            "pymobiledevice3.usbmux": SimpleNamespace(list_devices=AsyncMock(return_value=links)),
            "pymobiledevice3.lockdown": SimpleNamespace(create_using_usbmux=create),
        }
        with patch.dict(sys.modules, modules):
            targets = asyncio.run(dc.usb_targets())
        create.assert_awaited_once_with(serial="secret", connection_type="USB", autopair=False)
        self.assertEqual(len(targets), 1)
        self.assertEqual(targets[0].developer, "enabled")
        self.assertNotIn("secret", str(targets[0].summary()))

    def test_windows_probe_redacts_identity_and_never_runs_xcode(self):
        app = dc.Installed(HOST, "GLaDiOS", "iu", {"private": "hidden", d.MEMORY[0]: True}, False)
        with (
            patch.object(d, "WINDOWS", True),
            patch.object(dc, "connected", return_value=[TARGET]),
            patch.object(dc, "control", side_effect=AssertionError),
            patch.object(dc, "inspect_device", return_value=dc.Snapshot(TARGET, [app])) as inspect,
        ):
            result = invoke("probe")
            inspect.assert_called_once_with(TARGET, "auto", True)
            self.assertTrue(result["installedGrants"]["memoryLimit"])
            self.assertFalse(result["installedGrants"]["extendedVA"])
            self.assertNotIn("hidden", str(result))
            self.assertNotIn(HOST, str(result))

    def test_helper_deletion_and_extra_tunnel_fail(self):
        for override in (
            {"memoryHost": False},
            {"jitHelper": False},
            {"packetTunnel": False},
            {"jitHelper": 1},
        ):
            with self.assertRaises(dc.Problem):
                dc.validate_report(dict(FULL, **override), CHECK)
        self.assertNotIn("jitHelper", dc.validate_report(REPORT, CHECK))
        self.assertTrue(dc.validate_report(FULL, CHECK)["memoryHost"])

    def manual(self, *reports):
        container = SimpleNamespace(
            exists=AsyncMock(return_value=True),
            stat=AsyncMock(return_value={"st_ifmt": "S_IFREG", "st_size": 222}),
            get_file_contents=AsyncMock(side_effect=[json.dumps(r).encode() for r in reports]),
        )
        with patch.object(asyncio, "sleep", new=AsyncMock()), contextlib.redirect_stderr(io.StringIO()):
            return asyncio.run(dc.wait_for_selfcheck(container, (2316, 1512), attempts=len(reports) - 1))

    def test_manual_read_requires_a_new_user_check(self):
        stale = dict(FULL, check="b" * 32)
        result = self.manual(stale, stale, FULL)
        self.assertTrue(result["usbPanelMatches"])
        self.assertNotIn("check", result)
        self.assertNotIn("manual", result)
        for last in [stale, dict(FULL, manual=False), dict(FULL, check="bad"), REPORT]:
            with self.assertRaises(dc.Problem):
                self.manual(stale, last)

    def test_manual_verify_never_opens_or_stops_application(self):
        app = dc.Installed(HOST, "GLaDiOS", "is", embedded=True)
        snap = dc.Snapshot(TARGET, [app], (2316, 1512))
        with (
            patch.object(dc, "paired_request", return_value=dc.validate_report(FULL, CHECK)) as read,
            patch.object(dc, "paired_process", side_effect=AssertionError),
            patch.object(dc, "control", side_effect=AssertionError),
        ):
            self.assertTrue(dc.verify(snap, app, manual=True)["jitHelper"])
            read.assert_called_once_with(TARGET, dc.paired_selfcheck, HOST, snap.panel, timeout=120)


if __name__ == "__main__":
    unittest.main()
