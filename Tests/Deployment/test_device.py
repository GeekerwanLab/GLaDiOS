"""Offline behavioral checks. Never contact a phone or sign with a real account."""

import contextlib
import hashlib
import io
import json
import plistlib
import sys
import tempfile
import unittest
import zipfile
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Deploy/gladios-deploy/scripts"))
import deploy
import device_check as dc


def row(key="a", connection="wired", kind="iPad", real="physical", paired=True):
    return {
        "identifier": "core-" + key,
        "hardwareProperties": {
            "deviceType": kind,
            "udid": "private-" + key,
            "reality": real,
            "marketingName": kind + " test",
        },
        "deviceProperties": {
            "osVersionNumber": "27.2.1",
            "developerModeStatus": "enabled",
            "name": "do-not-print-this-name",
        },
        "connectionProperties": {
            "tunnelState": "connected",
            "transportType": connection,
            "pairingState": "paired" if paired else "unpaired",
        },
    }


APP = dc.Installed("local.test.games", "GLaDiOS", "ir", embedded=True)
TARGET = dc.targets([row()])[0]
CHECK = "a" * 32
REPORT = {
    "schema": 1,
    "check": CHECK,
    "build": "is",
    "panel": "2316x1512",
    "newGameDefault": "1158x756",
    "desktopBase": "1600x900",
    "memoryMiB": 7850,
    "refreshHz": 60,
    "temporalFX": True,
    "spatialFX": True,
    "memoryLimit": True,
    "extendedVA": True,
    "transport": "embedded",
}


class DiscoveryTests(unittest.TestCase):
    def test_legacy_and_current_installs_share_upgrade_detection(self):
        legacy = replace(APP, name="iDeck")
        snapshot = dc.Snapshot(TARGET, [legacy])
        self.assertEqual(snapshot.resolve("auto"), (APP.bundle, legacy))
        self.assertEqual(snapshot.summary()["iDeckInstalls"], 1)
        self.assertEqual(snapshot.summary()["gladiosInstalls"], 1)
        other = replace(APP, bundle="local.other.games")
        mixed = dc.Snapshot(TARGET, [other, legacy])
        self.assertEqual(mixed.summary()["iDeckInstalls"], 2)
        with self.assertRaises(dc.Problem):
            mixed.resolve("auto")
        self.assertEqual(mixed.resolve(legacy.bundle)[1], legacy)
        self.assertEqual(mixed.resolve(other.bundle)[1], other)
        with self.assertRaises(dc.Problem):
            dc.Snapshot(TARGET, [replace(APP, name="GLaDiOS Pro")]).resolve(APP.bundle)


    def test_paired_refresh_ignores_simulators_and_never_reconnects_implicitly(self):
        sleeping = row("air", "localNetwork")
        sleeping["connectionProperties"]["tunnelState"] = "disconnected"
        rows = [sleeping, row("sim", real="simulated")]
        self.assertEqual(dc.targets(rows), [])
        with patch.object(dc, "control", side_effect=[{"devices": rows}, row("air", "localNetwork")]) as query:
            self.assertEqual(dc.select_target("paired").udid, "private-air")
            self.assertEqual(query.call_args.args, ("device", "info", "details", "--device", "core-air"))

    def test_paired_refresh_rejects_ambiguous_untrusted_and_swapped_targets(self):
        for group in [[], [row(), row("b")], [row(paired=False)]]:
            with patch.object(dc, "control", return_value={"devices": group}) as query, self.assertRaises(dc.Problem):
                dc.select_target("paired")
            query.assert_called_once()
        for detail in [row("other"), dict(row(), identifier="other"), row(paired=False)]:
            with patch.object(dc, "control", side_effect=[{"devices": [row()]}, detail]), self.assertRaises(dc.Problem):
                dc.select_target("paired")

    def test_preflight_waits_for_connection_and_trust_only(self):
        with (patch.object(dc.time, "sleep") as sleep,
              patch.object(dc, "connected", side_effect=[[], dc.targets([row(paired=False)]), [TARGET]])):
            self.assertEqual(dc.select_target("auto", 7), TARGET)
            self.assertEqual(sleep.call_count, 2)
        with (patch.object(dc, "connected", return_value=[]), patch.object(dc.time, "monotonic", side_effect=[0, 3]),
              self.assertRaises(dc.Problem)):
            dc.select_target("auto", 2)
        with patch.object(dc, "connected", return_value=[TARGET, TARGET]), self.assertRaises(dc.Problem):
            dc.select_target("auto", 5)

    def test_multiple_devices_never_guess(self):
        rows = [row(), row("phone", kind="iPhone")]
        with self.assertRaises(dc.Problem):
            dc.select(dc.targets(rows), "auto")
        choice = dc.select(dc.targets(rows), "core-phone")
        self.assertEqual(choice.udid, "private-phone")
        self.assertEqual(dc.select(dc.targets(rows), "private-phone"), choice)
        with self.assertRaises(dc.Problem):
            dc.select(dc.targets(rows), "iPhone test")

    def test_auto_only_one_physical_usb(self):
        rows = [
            row(),
            row("sim", real="simulated"),
            row("tv", kind="appleTV"),
            row("air", connection="localNetwork"),
            row("off", connection=None),
        ]
        self.assertEqual(dc.select(dc.targets(rows), "auto"), TARGET)
        for group in ([], rows[1:], [row(paired=False)], [row(), row("b", paired=False)]):
            with self.assertRaises(dc.Problem):
                dc.select(dc.targets(group), "auto")

    def test_replacement_target(self):
        other = dc.Installed("local.test.other", "GLaDiOS")
        wrong = dc.Installed("local.test.music", "Music")
        snap = dc.Snapshot(TARGET, [APP, other, wrong])
        with self.assertRaises(dc.Problem):
            snap.resolve("auto")
        self.assertEqual(snap.resolve(APP.bundle)[1], APP)
        self.assertIsNone(snap.resolve("local.test.brandnew")[1])
        with self.assertRaises(dc.Problem):
            snap.resolve(wrong.bundle)
        with self.assertRaises(dc.Problem):
            snap.resolve("x' OR TRUEPREDICATE")

    def test_no_private_fields_in_plan_or_probe(self):
        app = dc.Installed("local.owner.privateapp", "GLaDiOS", "ir", {"private": "hidden"})
        snap = dc.Snapshot(TARGET, [app], (2316, 1512), 51 << 30)
        with (
            patch.object(dc, "connected", return_value=[TARGET]),
            patch.object(dc, "inspect_device", return_value=snap),
            patch.object(sys, "argv", ["deploy.py", "probe"]),
        ):
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                deploy.main()
            printed = out.getvalue()
            self.assertEqual(json.loads(printed)["aspect"], "193:126")
            self.assertEqual(json.loads(printed)["availableMiB"], 51 * 1024)
            for personal in ("private", "core-a", "hidden", "do-not-print-this-name"):
                self.assertNotIn(personal, printed)

    def test_panel_fallback_and_rotation(self):
        self.assertEqual(dc.dimensions(1512, 2316), (2316, 1512))
        for w, h in [(0, 1512), (1920, None), (True, 2200), (50000, 1512), (320, 200)]:
            self.assertIsNone(dc.dimensions(w, h))
        snap = dc.Snapshot(TARGET, [])
        self.assertEqual(snap.summary()["displaySource"], "read-on-launch")
        self.assertNotIn("panel", snap.summary())

    def test_version_is_numeric(self):
        self.assertGreater(dc.version("27.10"), dc.version("27.9.9"))
        self.assertEqual(dc.version("18"), dc.version("18.0.0"))
        with self.assertRaises(dc.Problem):
            dc.version("unknown")


class ReadbackTests(unittest.TestCase):
    def test_usb_launch_denial_after_profile_validation_is_private(self):
        from types import SimpleNamespace
        from unittest.mock import AsyncMock

        class DTXNsError(Exception):
            error = SimpleNamespace(domain="com.apple.dt.deviceprocesscontrolservice", code=2)

        denied = DTXNsError("private.bundle.id could not launch")
        app = replace(APP, profile_validated=True)
        with (patch.object(dc, "usb_errors", return_value=(DTXNsError,)),
              patch.object(dc, "paired_verify", new=AsyncMock(side_effect=denied)) as launch,
              self.assertRaises(dc.LaunchSecurityError) as caught):
            dc.verify(dc.Snapshot(TARGET, [app]), app, usb=True, wait_trust=60)
        launch.assert_awaited_once()
        self.assertNotIn("private", str(caught.exception))
        self.assertIn("VPN 与设备管理", str(caught.exception))
        self.assertIn("不要重复安装", str(caught.exception))

    def test_xcode_security_refusal_is_specific_but_private(self):
        failure = dc.subprocess.CompletedProcess([], 1, b"", b"private@example.org profile has not been explicitly trusted")
        with (patch.object(dc.subprocess, "run", return_value=failure),
              self.assertRaises(dc.LaunchSecurityError) as caught):
            dc.control("device", "process", "launch", "--device", "private-a", "org.example.fixture")
        self.assertIn("VPN 与设备管理", str(caught.exception))
        self.assertNotIn("private", str(caught.exception))

    def test_trust_wait_tolerates_device_restart_then_launches_once(self):
        pending = replace(APP, profile_validated=False)
        trusted = replace(APP, profile_validated=True)
        snap = dc.Snapshot(TARGET, [pending])
        with (patch.object(dc, "inspect_device", side_effect=[
                dc.Problem("restarting"), snap, dc.Snapshot(TARGET, [trusted])]) as query,
              patch.object(dc.time, "sleep"), patch.object(dc, "verify_core", return_value={**REPORT, "build": "ir"}) as launch,
              contextlib.redirect_stderr(io.StringIO())):
            self.assertTrue(dc.verify(snap, pending, wait_trust=60)["memoryLimit"])
            self.assertEqual(query.call_count, 3)
            query.assert_called_with(TARGET, pending.bundle, usb=True)
            launch.assert_called_once()

    def test_untrusted_changed_missing_or_unknown_profile(self):
        pending = replace(APP, profile_validated=False)
        snap = dc.Snapshot(TARGET, [pending])
        with (patch.object(dc, "verify_core", side_effect=AssertionError),
              contextlib.redirect_stderr(io.StringIO()), patch.object(dc.time, "sleep")):
            with self.assertRaises(dc.LaunchSecurityError):
                dc.verify(snap, pending)
            with patch.object(dc.time, "monotonic", side_effect=[0, 3]), self.assertRaises(dc.LaunchSecurityError):
                dc.verify(snap, pending, wait_trust=1)
            for changed in (dc.Snapshot(TARGET, []),
                            dc.Snapshot(TARGET, [replace(APP, build="other", profile_validated=True)]),
                            dc.Snapshot(replace(TARGET, udid="other"), [replace(APP, profile_validated=True)])):
                with patch.object(dc, "inspect_device", return_value=changed), self.assertRaises(dc.Problem):
                    dc.verify(snap, pending, wait_trust=30)
        for validated in (True, None):
            with patch.object(dc, "inspect_device", side_effect=AssertionError):
                dc.wait_for_trust(snap, replace(APP, profile_validated=validated), 10)

    def test_comparison_with_sign_output(self):
        expected = {
            "action": "sign",
            "signedSHA256": "b" * 64,
            "packageBuild": "is",
            "transport": "embedded",
            "memoryLimit": True,
            "extendedVA": True,
            "panel": "2316x1512",
        }
        deploy.compare_report(REPORT, expected)
        for change in (
            {"build": "ir"},
            {"transport": "companion"},
            {"extendedVA": False},
            {"panel": "2732x2048"},
            {"usbPanelMatches": False},
        ):
            with self.assertRaises(dc.Problem):
                deploy.compare_report({**REPORT, **change}, expected)

    def test_allowlist_and_separate_default(self):
        result = dc.validate_report({**REPORT, "note": "private value"}, CHECK, (2316, 1512))
        self.assertNotIn("note", result)
        self.assertNotIn("check", result)
        self.assertTrue(result["usbPanelMatches"])
        self.assertNotEqual(result["desktopBase"], result["newGameDefault"])
        self.assertNotIn("frameGenerationFX", result)
        for capable in (False, True):
            current = dc.validate_report({**REPORT, "frameGenerationFX": capable}, CHECK)
            self.assertIs(current["frameGenerationFX"], capable)

    def test_reject_stale_invalid_and_stretched(self):
        for changes in (
            {"check": "previous"},
            {"build": None},
            {"newGameDefault": "1280x720"},
            {"newGameDefault": "1157x756"},
            {"panel": "1512x2316"},
            {"transport": "unknown"},
            {"memoryMiB": False},
            {"spatialFX": 1},
            {"frameGenerationFX": 1},
            {"desktopBase": "0x0"},
        ):
            with self.assertRaises(dc.Problem):
                dc.validate_report({**REPORT, **changes}, CHECK)

    def test_expected_build_and_route(self):
        for app in [APP, dc.Installed("local.test.games", "GLaDiOS", "is", embedded=False)]:
            mock_launch = patch.object(dc, "verify_core", return_value=dc.validate_report(REPORT, CHECK))
            with mock_launch, self.assertRaises(dc.Problem):
                dc.verify(dc.Snapshot(TARGET, [app]), app)

    def test_fresh_nonce_after_stale_file(self):
        calls = []

        def control(*args, **options):
            calls.append(args)
            if args[1:3] == ("process", "launch"):
                self.assertNotIn("--terminate-existing", args)
                self.assertEqual(
                    json.loads(args[args.index("--environment-variables") + 1])["IDECK_DEPLOY_CHECK"], CHECK
                )
                return {}
            dst = args[args.index("--destination") + 1]
            dst.write_text(json.dumps(dict(REPORT, check="old" if len(calls) == 2 else CHECK)))
            return {}

        with (
            patch.object(dc, "control", side_effect=control),
            patch.object(dc.secrets, "token_hex", return_value=CHECK),
            patch.object(dc.time, "sleep"),
        ):
            outcome = dc.verify_core(dc.Snapshot(TARGET, [APP]), APP)
        self.assertEqual(outcome["build"], "is")
        self.assertEqual(len(calls), 3)


class InstallTests(unittest.TestCase):
    def test_coredevice_process_urls(self):
        def check(*paths):
            rows = [{"executable": path} for path in paths]
            with patch.object(dc, "control", return_value={"runningProcesses": rows}) as call:
                try:
                    dc.require_idle("target")
                finally:
                    call.assert_called_once_with("device", "info", "processes", "--device", "target")

        check("file:///var/Other.app/Other", "/private/var/Madeira.app/PlugIns/Helper.appex/Helper")
        for path in ("/private/var/Madeira.app/Madeira",
                     "file:///var/Apps%20Folder/Madeira.app/Madeira",
                     "file:/var/x/Madeira.app/Madeir%61"):
            with self.subTest(path=path), self.assertRaisesRegex(dc.Problem, "正在运行"):
                check("file:///usr/bin/any", path)
        for result in ({}, {"runningProcesses": []}, {"runningProcesses": [{}]},
                       {"runningProcesses": [{"executable": None}]},
                       {"runningProcesses": [{"executable": "unknown"}]}):
            with patch.object(dc, "control", return_value=result), self.assertRaisesRegex(dc.Problem, "无法核实"):
                dc.require_idle("target")

    def test_empty_or_unchanged_build_does_not_confirm_install(self):
        unknown = dc.Installed(APP.bundle, "GLaDiOS")
        current = dc.Installed(APP.bundle, "GLaDiOS", "is")
        for previous, now in [(unknown, unknown), (APP, unknown), (current, current), (unknown, current)]:
            result = deploy.installation_result(previous, now, "is")
            self.assertIsNone(result["installed"])
            self.assertFalse(result["buildChangeVerified"])
            self.assertEqual(result["next"], "verify")
        self.assertTrue(deploy.installation_result(APP, current, "is")["installed"])
        with self.assertRaises(dc.Problem):
            deploy.installation_result(APP, APP, "is")

    def test_explicit_ids_still_check_prior_application(self):
        for option in (["--previous-app", "old.app"], ["--connected"]):
            with (
                patch.object(dc, "connected", return_value=[TARGET]),
                patch.object(dc, "inspect_device", return_value=dc.Snapshot(TARGET, [APP])) as check,
                patch.object(deploy, "previous_grants", side_effect=dc.Problem("checked")) as prior,
                patch.object(
                    sys, "argv", ["deploy.py", "plan", "--device", TARGET.udid, "--bundle", APP.bundle] + option
                ),
            ):
                with self.assertRaisesRegex(dc.Problem, "checked"):
                    deploy.main()
                check.assert_called_once_with(TARGET, APP.bundle, deploy.WINDOWS)
                self.assertIs(prior.call_args.args[0], APP)

    def test_capability_loss_and_identity_are_independent(self):
        original = {
            "application-identifier": "T.example.game",
            "com.apple.developer.team-identifier": "T",
            "keychain-access-groups": ["T.example.game"],
            deploy.MEMORY[0]: True,
            deploy.VPN: [deploy.PACKET],
        }
        self.assertFalse(deploy.validate_upgrade(original, original, True))
        for field in (
            "application-identifier",
            "com.apple.developer.team-identifier",
            "keychain-access-groups",
        ):
            with self.assertRaises(dc.Problem):
                deploy.validate_upgrade(original, {**original, field: "new"}, True, allow_reduced=True)
        reduced = {**original, deploy.MEMORY[0]: False}
        with self.assertRaises(dc.Problem):
            deploy.validate_upgrade(original, reduced, False)
        self.assertEqual(
            deploy.validate_upgrade(original, reduced, False, True), [deploy.MEMORY[0], deploy.VPN]
        )

    def test_reject_unknown_identity(self):
        with self.assertRaises(dc.Problem):
            deploy.validate_upgrade({}, {}, False, True)

    def test_install_requires_explicit_upgrade(self):
        import argparse

        with patch.object(dc, "control") as command:
            for arg, existing in [(False, APP), (True, None)]:
                with self.assertRaises(dc.Problem):
                    deploy.install(
                        argparse.Namespace(upgrade=arg), dc.Snapshot(TARGET, [APP]), APP.bundle, existing
                    )
            command.assert_not_called()

    def test_minimum_os_and_untrusted_checksum(self):
        with tempfile.TemporaryDirectory() as temp:
            file = Path(temp) / "source.ipa"
            info = {
                "CFBundleDisplayName": "GLaDiOS",
                "CFBundleExecutable": "Madeira",
                "CFBundleIdentifier": deploy.BASE,
                "MinimumOSVersion": "28.0",
                "IDeckBuild": "is",
            }
            with zipfile.ZipFile(file, "w") as archive:
                archive.writestr("Payload/Madeira.app/Info.plist", plistlib.dumps(info))
            digest = hashlib.sha256(file.read_bytes()).hexdigest()
            self.assertEqual(deploy.package_info(file, digest)[0], info)
            with self.assertRaises(dc.Problem):
                deploy.package_info(file, digest, TARGET)
            with self.assertRaises(dc.Problem):
                deploy.package_info(file, "0" * 64)


if __name__ == "__main__":
    unittest.main()
