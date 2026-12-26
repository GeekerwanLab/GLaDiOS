"""End-to-end command dispatch using synthetic profiles, a test IPA and simulated USB endpoints."""
import json
import plistlib
import sys
import tempfile
import unittest
import zipfile
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from test_deploy import HOST, profile
from test_windows import FULL, TARGET, fake_ipa, invoke
import deploy as d
import device_check as dc
import xcode_profiles as xp

MEM, VA, DEBUG = d.MEMORY
TEAM = "TEAMABC123"
BID = "org.ideck.player.tteamabc123"


def fixture(suffix="", *, kind="personal", rights=(MEM,), network=False, host=HOST):
    p = profile(suffix, team=TEAM, bundle=host + suffix, network=network)
    p.caps.update({"get-task-allow": True, **dict.fromkeys(rights, True)})
    return d.Profile(p.path, p.team, p.prefix, p.bundle, p.expiry, p.identities, p.caps, kind, "fixture")


def suite(kind="personal", rights=(MEM,), network=False, host=HOST):
    return [fixture(kind=kind, rights=rights, network=network, host=host)] + [
        fixture(s, kind=kind, rights=(), network=n == d.TUNNEL, host=host)
        for n, s in d.EXTENSIONS.items() if network or n != d.TUNNEL
    ]


def live(**fields):
    return dict({**FULL, "memoryLimit": True, "debugMemory": False, "transport": "companion",
                 "packetTunnel": False, "extendedVA": False, "build": "iu", "processLimitMiB": 5840}, **fields)


def managed_profiles(kind="personal", rights=(MEM,), network=False):
    return [replace(p, prefix=TEAM, caps={**p.caps, "keychain-access-groups": [TEAM + ".*"]})
            for p in suite(kind, rights, network, BID)]


class ProfilePolicy(unittest.TestCase):
    def test_separate_install_does_not_send_standard_limit_package_to_device(self):
        with tempfile.TemporaryDirectory() as temp:
            package = Path(temp) / "standard.ipa"
            with zipfile.ZipFile(package, "w") as ipa:
                ipa.writestr("Payload/Madeira.app/Info.plist", plistlib.dumps({
                    "CFBundleIdentifier": HOST, "CFBundleDisplayName": "GLaDiOS",
                    "CFBundleExecutable": "Madeira", "MinimumOSVersion": "18.0", "IDeckBuild": "iu"
                }))
            snapshot = dc.Snapshot(TARGET, [])
            grants = fixture(rights=()).grants(HOST, main=True)
            with (patch.object(dc, "connected", return_value=[TARGET]),
                  patch.object(dc, "inspect_device", return_value=snapshot),
                  patch.object(d, "prepared", return_value=(grants, False)),
                  patch.object(dc, "control", side_effect=AssertionError),
                  patch.object(dc, "paired_request", side_effect=AssertionError)):
                with self.assertRaisesRegex(dc.Problem, "提高内存上限"):
                    invoke("install", "--bundle", HOST, "--source", package, "--sha256", d.digest(package))

    @unittest.skipUnless(sys.platform == "darwin", "macOS codesign")
    def test_mac_leaf_extraction_uses_no_private_identity(self):
        self.assertRegex(d.signing_certificate(Path("/usr/bin/codesign")), "^[0-9A-F]{40}$")

    def test_membership_evidence_distinguishes_original_duration_from_time_left(self):
        now = datetime.now(timezone.utc)
        meta = {"ExpirationDate": now + timedelta(hours=1), "CreationDate": now - timedelta(days=300)}
        self.assertEqual(d.profile_type(meta, {})[0], "developer")
        self.assertEqual(d.profile_type({"TimeToLive": 365}, {})[0], "developer")
        self.assertEqual(d.profile_type({**meta, "LocalProvision": True}, {VA: True})[0], "personal")
        self.assertEqual(d.profile_type({"TimeToLive": 7}, {MEM: True})[0], "unknown")
        self.assertEqual(d.profile_type({}, {VA: True})[0], "developer")
        self.assertEqual(d.profile_type({"ExpirationDate": now}, {MEM: True})[0], "unknown")

    def test_parse_local_profile_and_report_grants_match(self):
        blob = b"synthetic certificate"
        doc = dict(Entitlements={"application-identifier": TEAM + "." + HOST, "get-task-allow": True,
                                 "com.apple.developer.team-identifier": TEAM, MEM: True,
                                 "keychain-access-groups": [TEAM + ".*"]},
                   TeamIdentifier=[TEAM], ApplicationIdentifierPrefix=[TEAM], ProvisionedDevices=["device"],
                   DeveloperCertificates=[blob], ExpirationDate=datetime.now(timezone.utc) + timedelta(days=7),
                   LocalProvision=True)
        p = d.Profile.from_payload(Path("fixture"), doc, "DEVICE", {d.hashlib.sha1(blob).hexdigest().upper()})
        self.assertEqual((p.account, p.evidence), ("personal", "local-provision"))
        self.assertTrue(p.grants(HOST, main=True)[MEM])

    def test_personal_host_cannot_inherit_advanced_features(self):
        items = suite("personal", (MEM, VA, DEBUG), True)
        p = d.choose(items, HOST)
        self.assertFalse(p.native)
        self.assertEqual(p.report()["extensions"], 2)
        self.assertFalse(p.report()["debugMemory"] or p.report()["extendedVA"])
        for s, prof in p.profiles.items():
            grants = prof.grants(HOST + s, main=not s)
            self.assertEqual(set(grants) & {MEM, VA, DEBUG, d.VPN}, set() if s else {MEM})
        with self.assertRaises(dc.Problem):
            d.choose(items, HOST, mode="embedded")

    def test_prefer_real_limit_over_more_flags_or_vpn(self):
        items = suite("developer", (VA, DEBUG), True)
        p = d.choose([*items, fixture(kind="developer")], HOST)
        self.assertFalse(p.native)
        self.assertTrue(p.report()["memoryLimit"])
        self.assertFalse(p.report()["extendedVA"])
        items[0].caps[MEM] = "false"
        self.assertFalse(d.choose(items, HOST).report()["memoryLimit"])

    def test_infer_only_paired_explicit_ids(self):
        self.assertEqual(d.auto_bundle([profile(bundle="org.example.*")], None), (None, None))
        self.assertEqual(d.auto_bundle(suite()[:2], None), (None, None))
        self.assertEqual(d.auto_bundle(suite(), None), (HOST, TEAM))
        with self.assertRaises(dc.Problem):
            d.auto_bundle(suite() + suite(host="org.test.alternate"), None)

    def test_keep_existing_vpn_while_choosing_between_profiles(self):
        profiles = suite("developer", (MEM,), True)
        old = profiles[0].grants(HOST, provider=True, main=True)
        profiles.append(fixture(kind="developer", rights=(MEM, VA)))
        self.assertTrue(d.choose(profiles, HOST, previous=old).native)
        self.assertTrue(d.choose(profiles, HOST).report()["extendedVA"])

    def test_windows_entitlement_files_and_final_ipa_match_selected_profile(self):
        # Use the real per-bundle rcodesign argument builder and ZIP writer.
        # Stand in only for the external Windows certificate provider.
        for personal in (True, False):
            with self.subTest(personal=personal), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                source, output = root / "source.ipa", root / "signed.ipa"
                fake_ipa(source)
                records = suite("personal" if personal else "developer", d.MEMORY, True)
                for index, p in enumerate(records):
                    path = root / f"fixture-{index}.mobileprovision"
                    path.write_bytes(b"fixture")
                    records[index] = replace(p, path=path, identities=frozenset(["A" * 40]))
                selected = d.choose(records, HOST)
                captured = {}

                def sign_command(cmd, message, folder):
                    for i, option in enumerate(cmd):
                        if option == "--entitlements-xml-file":
                            scope, _, filename = cmd[i + 1].rpartition(":")
                            target = folder / "Payload/Madeira.app" / scope.replace("\\", "/")
                            captured[target] = d.read(folder / filename)

                with (
                    patch.object(d, "WINDOWS", True),
                    patch.object(d, "call", side_effect=AssertionError),
                    patch.object(d.win, "signer", return_value="rcodesign.exe"),
                    patch.object(d.win, "command", side_effect=sign_command),
                    patch.object(d.win, "signed", side_effect=lambda part: (captured[part], selected.cert)),
                ):
                    d.ipa_plan(source, selected, HOST, output)
                self.assertEqual(len(captured), 3 if personal else 4)
                for part, rights in captured.items():
                    suffix = d.EXTENSIONS.get(part.name, "")
                    self.assertEqual(rights["application-identifier"], "t." + HOST + suffix)
                    self.assertEqual(rights.get(MEM, False), not suffix)
                    self.assertEqual(rights.get(VA, False), not suffix and not personal)
                    self.assertEqual(rights.get(DEBUG, False), not suffix and not personal)
                    self.assertEqual(d.VPN in rights, not personal and part.name in ("Madeira.app", d.TUNNEL))
                with zipfile.ZipFile(output) as z:
                    self.assertEqual(any(d.TUNNEL in name for name in z.namelist()), not personal)
                    self.assertTrue(all(n.startswith("Payload/") for n in z.namelist()))
                    self.assertEqual(sum(n.endswith("embedded.mobileprovision") for n in z.namelist()), len(captured))


class AutoFlow(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root / "original.ipa"
        self.stage = self.root / "待签"
        self.profiles = self.root / "profiles"
        self.profiles.mkdir()
        (self.profiles / "test.mobileprovision").touch()
        fake_ipa(self.source)
        self.snapshot = dc.Snapshot(TARGET, [])
        self.mock(dc, "connected", return_value=[TARGET])
        self.inspect = self.mock(dc, "inspect_device", return_value=self.snapshot)
        self.discover = self.mock(d, "discover", return_value=suite())
        self.paths = self.mock(d, "profile_dirs", return_value=[self.profiles])
        self.sign = self.mock(d, "ipa_plan", side_effect=lambda a, p, b, o: o.write_bytes(b"test signed"))
        self.install = self.mock(d, "install", return_value={"commandCompleted": True, "installed": None})
        self.verify = self.mock(dc, "verify", return_value=live())

    def mock(self, obj, field, **kwargs):
        m = patch.object(obj, field, **kwargs)
        self.addCleanup(m.stop)
        return m.start()

    def auto(self, *opts):
        return invoke("auto", "--source", self.source, "--sha256", d.digest(self.source), *opts)

    def test_both_platforms_resolve_the_same_profile_and_never_write_during_plan(self):
        for win in (False, True):
            for kind, features, native in [("developer", d.MEMORY, True), ("personal", [MEM], False),
                                            ("developer", [MEM], False), ("unknown", [MEM], False)]:
                with self.subTest(win=win, kind=kind, native=native), patch.object(d, "WINDOWS", win):
                    self.discover.return_value = suite(kind, features, native)
                    result = self.auto()
                    self.assertEqual(result["accountType"], kind)
                    self.assertEqual(result["route"], "windows-store" if win else "xcode")
                    self.assertEqual(result["transport"], "embedded" if native else "companion")
                    self.assertEqual(result["debugMemory"], native)
                    self.assertEqual(result["next"], "sign")
                    self.assertNotIn(HOST, str(result))
                    self.assertNotIn(TEAM, str(result))
                    self.assertNotIn(TARGET.udid, str(result))
        self.sign.assert_not_called()
        self.install.assert_not_called()

    def test_fresh_install_sign_and_verify_with_the_same_device(self):
        after = dc.Snapshot(TARGET, [dc.Installed(HOST, "GLaDiOS", "iu")])
        self.inspect.side_effect = [self.snapshot, self.snapshot, after]
        result = self.auto("--stage", self.stage, "--install")
        self.assertTrue(result["installed"] and result["helpersPresent"] and result["signedSettingsMatch"])
        report = json.loads((self.stage / "report.json").read_bytes())
        self.assertEqual(report["action"], "sign")
        self.assertNotIn(TARGET.udid, str(report))
        self.assertEqual(self.install.call_args.args[0].sha256, report["signedSHA256"])
        self.assertEqual(result["next"], "check-jit")
        self.install.assert_called_once()
        self.verify.assert_called_once()

    def test_explicit_personal_request_excludes_developer_teams_on_both_platforms(self):
        other = "OTHERAA456"
        paid = [replace(p, team=other) for p in suite("developer", d.MEMORY, True)]
        for win in (True, False):
            with (self.subTest(win=win), patch.object(d, "WINDOWS", win),
                  patch.object(xp, "team_hints", return_value=(set(), {other})) as hints):
                self.discover.return_value = paid + suite()
                result = self.auto("--personal-only")
                self.assertEqual((result["accountType"], result["next"]), ("personal", "sign"))
                self.assertFalse(result["extendedVA"] or result["debugMemory"])
                self.assertNotIn(other, str(result))
                self.assertNotIn(TEAM, str(result))
                with self.assertRaises(dc.Problem):
                    self.auto("--personal-only", "--team", other)
                self.discover.return_value = paid + suite("unknown")
                self.assertEqual(self.auto("--personal-only")["next"],
                                 "use-personal-signer" if win else "select-personal-team")
                if win:
                    hints.assert_not_called()
        self.sign.assert_not_called()

    def test_personal_selection_never_falls_back_to_default_account(self):
        self.paths.return_value = []
        with (patch.object(d, "WINDOWS", False), patch.object(xp, "team_hints", return_value=(set(), {TEAM})),
              patch.object(xp, "obtain", side_effect=AssertionError), patch.object(xp, "unique_team", side_effect=AssertionError)):
            for opts in ((), ("--team", TEAM), ("--team", "UNPROVEN01"), ("--mode", "embedded")):
                with self.assertRaises(dc.Problem):
                    self.auto("--personal-only", "--stage", self.stage, "--provision", *opts)
        self.sign.assert_not_called()

    def test_personal_renewal_requires_backup_and_original_team_before_refresh(self):
        old = fixture(host=BID).grants(BID, main=True)
        self.snapshot.apps.append(dc.Installed(BID, "GLaDiOS", "iu", old, False))
        self.discover.return_value = []
        with (patch.object(d, "WINDOWS", False), patch.object(xp, "team_hints", return_value=({TEAM}, set())),
              patch.object(xp, "obtain", side_effect=AssertionError)):
            preflight = self.auto("--personal-only")
            self.assertTrue(preflight["sameBuild"])
            self.assertEqual(preflight["next"], "confirm-upgrade-and-backup")
            self.assertEqual(self.auto("--personal-only", "--upgrade")["next"], "provision-personal")
            with self.assertRaises(dc.Problem):
                self.auto("--personal-only", "--upgrade", "--team", "OTHERAA456")
        self.install.assert_not_called()

    def test_new_personal_team_can_be_selected_without_requesting_its_id(self):
        self.paths.return_value = []
        with (patch.object(d, "WINDOWS", False), patch.object(xp, "team_hints", return_value=({TEAM}, set())),
              patch.object(xp, "obtain", return_value=(BID, TEAM, suite(host=BID))) as obtain):
            status = self.auto("--personal-only")
            self.assertEqual(status["next"], "provision-personal")
            self.assertEqual(status["accountType"], "unknown")
            self.assertNotIn(TEAM, str(status))
            obtain.assert_not_called()
            stage = self.auto("--personal-only", "--provision", "--stage", self.stage)
            self.assertEqual(stage["next"], "install")
            self.assertEqual(obtain.call_args.args[4], TEAM)
            self.assertTrue(obtain.call_args.kwargs["personal_only"])
        self.install.assert_not_called()

    def test_wait_operations_do_not_write_or_switch_transports(self):
        for options in (("--wait-device", 22, "--stage", self.stage), ("--wait-device", 0), ("--wait-device", 901),
                        ("--wait-device", -1), ("--wait-device", 1, "--device", "paired"),
                        ("--wait-trust", 30), ("--wait-trust", 0), ("--wait-trust", 901, "--install", "--stage", self.stage),
                        ("--device", "paired", "--usb")):
            with self.subTest(opts=options), self.assertRaises(dc.Problem):
                self.auto(*options)
        self.assertEqual(self.auto("--wait-device", 1)["next"], "sign")
        self.sign.assert_not_called()
        self.install.assert_not_called()

    def test_trust_denial_is_pending_and_never_an_install_retry(self):
        self.inspect.side_effect = [self.snapshot, self.snapshot, dc.Snapshot(TARGET, [dc.Installed(HOST, "GLaDiOS")])]
        self.verify.side_effect = dc.LaunchSecurityError("trust")
        status = self.auto("--stage", self.stage, "--install", "--wait-trust", 120)
        self.assertEqual(status["next"], "verify-only")
        self.assertEqual(status["memoryStatus"], "verification-pending")
        self.assertEqual(status["verificationIssue"], "trust-or-signature")
        self.assertEqual(self.verify.call_args.kwargs["wait_trust"], 120)
        self.install.assert_called_once()

    def test_failed_receipt_never_reinstalls(self):
        self.inspect.side_effect = [self.snapshot, self.snapshot, dc.Snapshot(TARGET, [dc.Installed(HOST, "GLaDiOS")])]
        self.verify.return_value = live(memoryLimit=False)
        result = self.auto("--stage", self.stage, "--install")
        self.assertEqual(result["next"], "verify-only")
        self.assertIsNone(result["signedSettingsMatch"])
        self.install.assert_called_once()

    def test_no_profile_prepares_without_claiming_account_or_grant(self):
        self.paths.return_value = []
        with patch.object(d, "WINDOWS", True), patch.object(d.win, "identities", side_effect=AssertionError):
            dry = self.auto()
            self.assertNotIn("preparedSHA256", dry)
            self.assertEqual(dry["signingProfile"], "legacy")
            result = self.auto("--stage", self.stage, "--install")
        self.assertEqual(result["accountType"], "unknown")
        self.assertEqual(result["route"], "external")
        self.assertFalse(result["installed"] or result["signed"])
        self.assertEqual(d.digest(self.stage / "GLaDiOS-for-signing.ipa"), result["preparedSHA256"])
        self.assertNotIn("memoryLimit", result)
        self.discover.assert_not_called()
        self.install.assert_not_called()

    def test_first_interactive_install_can_prepare_before_developer_mode(self):
        device = replace(TARGET, developer="disabled")
        self.snapshot.target = device
        with patch.object(dc, "connected", return_value=[device]):
            self.assertEqual(self.auto("--stage", self.stage, "--install")["next"], "enable-developer-mode")
            self.assertFalse(self.stage.exists())
            self.paths.return_value = []
            result = self.auto("--stage", self.stage, "--install")
            self.assertEqual(result["next"], "interactive-sign")
            self.assertTrue((self.stage / "GLaDiOS-for-signing.ipa").is_file())
        self.sign.assert_not_called()
        self.install.assert_not_called()

    def test_wait_after_interactive_signing_detects_dropped_memory(self):
        self.paths.return_value = []
        with patch.object(d, "inspect_universal", wraps=d.inspect_universal) as inspect:
            data, size, minimum = inspect(self.source, d.digest(self.source))
            inspect.return_value = ({**data, "IDeckSigningRequest": d.PERSONAL_REQUEST}, size, minimum)
            result = self.auto("--stage", self.stage)
        self.assertEqual(result["memoryStatus"], "requested")
        report = self.stage / "report.json"
        self.inspect.side_effect = [self.snapshot, dc.Snapshot(TARGET, [dc.Installed(HOST, "GLaDiOS", "iu")])]
        self.verify.return_value = live(memoryLimit=False)
        with patch.object(d.time, "sleep") as sleep:
            status = invoke("verify", "--prepared-report", report, "--wait", "4")
        sleep.assert_called_once()
        self.assertFalse(status["preparedSettingsMatch"])
        self.assertEqual(status["memoryStatus"], "request-not-granted")
        self.assertEqual(status["next"], "review-memory-signing")
        self.install.assert_not_called()

    def test_report_cannot_select_a_different_device(self):
        self.paths.return_value = []
        self.auto("--stage", self.stage)
        with patch.object(dc, "connected", return_value=[replace(TARGET, udid="different")]):
            with self.assertRaises(dc.Problem):
                invoke("verify", "--prepared-report", self.stage / "report.json", "--wait", 5)
        self.verify.assert_not_called()

    def test_missing_authority_does_not_switch_account_or_downgrade(self):
        self.discover.return_value = []
        with self.assertRaises(dc.Problem):
            self.auto("--stage", self.stage, "--profiles", self.profiles)
        self.discover.return_value = suite(rights=())
        self.assertEqual(self.auto("--stage", self.stage)["next"], "refresh-memory-profile")
        self.assertFalse(self.stage.exists())
        self.assertFalse(self.auto("--stage", self.stage, "--allow-reduced")["memoryLimit"])
        self.sign.assert_called_once()

    def test_upgrade_uses_original_team_and_never_silently_changes_permissions(self):
        old = fixture(kind="developer", rights=(MEM, VA)).grants(HOST, main=True)
        self.snapshot.apps.append(dc.Installed(HOST, "GLaDiOS", "ir", old, False))
        self.assertEqual(self.auto("--stage", self.stage)["next"], "confirm-upgrade-and-backup")
        result = self.auto("--stage", self.stage, "--upgrade")
        self.assertEqual(result["next"], "review-capabilities-lost")
        self.assertEqual(result["capabilitiesLost"], [VA])
        with self.assertRaises(dc.Problem):
            self.auto("--stage", self.stage, "--upgrade", "--team", "OTHER", "--allow-reduced")
        self.discover.return_value = []
        self.assertEqual(self.auto("--stage", self.stage, "--upgrade")["next"], "use-original-signer")
        self.assertFalse(self.stage.exists())
        self.install.assert_not_called()

    def test_windows_never_attempts_xcode(self):
        with patch.object(d, "WINDOWS", True), patch.object(xp, "obtain", side_effect=AssertionError):
            with self.assertRaises(dc.Problem):
                self.auto("--stage", self.stage, "--provision")

    def test_xcode_only_on_explicit_request(self):
        self.paths.return_value = []
        with patch.object(xp, "obtain", return_value=(BID, TEAM, suite(host=BID))) as obtain:
            self.auto()
            obtain.assert_not_called()
            result = self.auto("--stage", self.stage, "--provision")
            self.assertEqual(result["next"], "install")
            obtain.assert_called_once()

    def test_initial_personal_signing_reuses_existing_grant_even_with_permission(self):
        self.discover.return_value = managed_profiles()
        with (patch.object(d, "WINDOWS", False), patch.object(xp, "team_hints", return_value=({TEAM}, set())),
              patch.object(xp, "obtain", side_effect=AssertionError)):
            result = self.auto("--personal-only", "--stage", self.stage, "--provision")
        self.assertTrue(result["signed"] and result["memoryLimit"])
        self.assertEqual(result["extensions"], 2)

    def test_initial_missing_personal_grant_requests_xcode_only_after_approval(self):
        self.discover.return_value = managed_profiles(rights=())
        with (patch.object(d, "WINDOWS", False), patch.object(xp, "team_hints", return_value=({TEAM}, set())),
              patch.object(xp, "obtain", return_value=(BID, TEAM, managed_profiles())) as obtain):
            preflight = self.auto("--personal-only")
            self.assertTrue(preflight["canProvisionWithXcode"])
            self.assertEqual(preflight["next"], "refresh-memory-profile")
            obtain.assert_not_called()
            self.sign.assert_not_called()
            result = self.auto("--personal-only", "--stage", self.stage, "--provision")
            obtain.assert_called_once()
            self.assertTrue(obtain.call_args.kwargs["personal_only"])
            self.assertTrue(result["memoryLimit"] and result["signed"])

    def test_windows_new_personal_install_stages_requested_package_and_waitable_report(self):
        fake_ipa(self.source, request_memory=True)
        self.discover.return_value = suite("developer", (MEM, VA))
        with patch.object(d, "WINDOWS", True), patch.object(xp, "obtain", side_effect=AssertionError):
            self.assertEqual(self.auto("--personal-only")["next"], "use-personal-signer")
            result = self.auto("--personal-only", "--stage", self.stage)
            self.assertEqual((result["next"], result["requiredAccount"]), ("interactive-sign", "personal"))
            self.assertTrue(result["memoryLimitRequested"])
            self.assertFalse(result["signed"] or result["installed"])
            self.assertNotIn("memoryLimit", result)
            self.assertEqual(d.digest(self.stage / "GLaDiOS-for-signing.ipa"), result["preparedSHA256"])
            self.inspect.return_value = dc.Snapshot(TARGET, [dc.Installed(HOST, "GLaDiOS", "iu")])
            checked = invoke("verify", "--prepared-report", self.stage / "report.json", "--wait", 20)
            self.assertTrue(checked["preparedSettingsMatch"] and checked["helpersPresent"])
            self.assertEqual(checked["memoryStatus"], "granted")
        self.sign.assert_not_called()
        self.install.assert_not_called()

    def test_memory_repair_is_not_a_new_install_upgrade_or_downgrade(self):
        def repair(*args):
            return self.auto("--repair-memory", "--stage", self.stage, "--upgrade", "--install", *args)

        with self.assertRaisesRegex(dc.Problem, "已有"):
            repair()
        self.snapshot.apps.append(dc.Installed(BID, "GLaDiOS"))
        self.assertEqual(repair()["next"], "inspect-installed-signature")
        old = managed_profiles()[0].grants(BID, main=True)
        self.snapshot.apps[0] = dc.Installed(BID, "GLaDiOS", "iu", old, False)
        self.assertEqual(repair()["next"], "verify-installed")
        old.pop(MEM)
        for flags in [("--mode", "embedded"), ("--allow-reduced",), ("--team", "OTHERAA456")]:
            with self.assertRaises(dc.Problem):
                repair(*flags)
        self.snapshot.apps[0].build = "previous"
        with self.assertRaisesRegex(dc.Problem, "同一构建"):
            repair()
        self.discover.assert_not_called()
        self.sign.assert_not_called()
        self.install.assert_not_called()
        self.assertFalse(self.stage.exists())

    def test_repair_keeps_existing_transport_and_uses_local_profiles_before_requesting(self):
        old = managed_profiles(rights=())[0].grants(BID, main=True)
        self.snapshot.apps.append(dc.Installed(BID, "GLaDiOS", "iu", old, False))
        self.discover.return_value = managed_profiles("developer", (MEM,), True)
        with patch.object(d, "WINDOWS", False), patch.object(xp, "obtain", side_effect=AssertionError):
            self.assertEqual(self.auto("--repair-memory", "--stage", self.stage)["next"], "confirm-upgrade-and-backup")
            result = self.auto("--repair-memory", "--stage", self.stage, "--upgrade", "--provision", "--install")
        self.assertEqual(result["transport"], "companion")
        self.assertTrue(result["signedSettingsMatch"] and result["helpersPresent"])
        self.assertEqual(result["memoryStatus"], "granted")
        self.assertNotIn(TEAM, json.dumps(result))
        self.assertNotIn(BID, json.dumps(result))
        self.install.assert_called_once()

    def test_repair_requires_permission_for_managed_bundle_and_no_alternate_account(self):
        old = managed_profiles(rights=())[0].grants(BID, main=True)
        self.snapshot.apps.append(dc.Installed(BID, "GLaDiOS", "iu", old, False))
        self.discover.return_value = []
        flags = ("--repair-memory", "--upgrade")
        with patch.object(d, "WINDOWS", True):
            self.assertEqual(self.auto(*flags)["next"], "use-original-signer")
        with (patch.object(d, "WINDOWS", False),
              patch.object(xp, "obtain", return_value=(BID, TEAM, managed_profiles())) as obtain):
            self.assertEqual(self.auto(*flags)["next"], "refresh-memory-profile")
            obtain.assert_not_called()
            self.snapshot.apps[0].bundle = HOST
            self.assertEqual(self.auto(*flags, "--provision", "--stage", self.stage)["next"], "use-original-signer")
            obtain.assert_not_called()
            self.snapshot.apps[0].bundle = BID
            status = self.auto(*flags, "--provision", "--stage", self.stage)
            self.assertTrue(status["signed"] and status["memoryLimit"])
            obtain.assert_called_once()
            self.assertTrue(obtain.call_args.kwargs["repair_memory"])
            self.assertEqual(obtain.call_args.args[3:5], (BID, TEAM))

    def test_separate_sign_requires_a_real_limit_by_default(self):
        self.discover.return_value = suite(rights=())
        args = ("sign", "--source", self.source, "--sha256", d.digest(self.source),
                "--device", "TESTDEVICE", "--bundle", HOST, "--out", self.root / "new.ipa")
        with self.assertRaisesRegex(dc.Problem, "提高内存上限"):
            invoke(*args)
        self.sign.assert_not_called()
        # Keep the existing explicit, user-approved fallback for low-memory devices.
        with patch.object(d, "ipa_plan", side_effect=lambda a, p, b, o, diag: o.write_bytes(b"signed")):
            self.assertFalse(invoke(*args, "--allow-reduced")["memoryLimit"])

    def test_ungranted_receipt_information_is_advisory_and_typed(self):
        for value, word in [(True, "原签名工具"), (False, "新的描述文件"), (None, "无法确定")]:
            report = live(memoryLimit=False)
            if value is not None:
                report["profileMemoryLimit"] = value
            runtime = dc.validate_report(report, report["check"])
            status = d.verification(runtime, True)
            self.assertEqual(status["next"], "review-memory-signing")
            self.assertIn(word, status["memoryAction"])
        for malformed in ["true", 1, None, {}]:
            with self.assertRaises(dc.Problem):
                dc.validate_report(dict(report, profileMemoryLimit=malformed), report["check"])
        self.install.assert_not_called()


class XcodeProfileTests(unittest.TestCase):
    def test_repair_requests_only_the_host_and_reuses_valid_helpers(self):
        for personal, network in ((True, False), (False, False), (False, True)):
            with self.subTest(personal=personal, network=network), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                kind = "personal" if personal else "developer"
                old_items = managed_profiles(kind, () if personal else (VA,), network)
                old = old_items[0].grants(BID, provider=network, main=True)
                old_file = root / "old"
                old_file.write_bytes(b"existing")
                local = [replace(p, path=old_file) for p in old_items]
                fresh = root / "fresh"
                fresh.write_bytes(b"issued")
                approved = managed_profiles(kind, (MEM,) if personal else (MEM, VA), network)
                names = ("memory", "jit", "memoryhost", "tunnel")
                copies = [replace(p, path=root / "profiles" / (label + ".mobileprovision"))
                          for label, p in zip(names, approved)]
                mode = "embedded" if network else "companion"
                with patch.object(xp, "request", return_value=fresh) as request:
                    _, _, profiles = xp.obtain(root, mode, TARGET, BID, TEAM, local, old,
                                               lambda *a: [p for p in copies if p.path.exists()],
                                               personal_only=personal, repair_memory=True)
                rights = {MEM: True}
                if not personal:
                    rights[VA] = True
                if network:
                    rights[d.VPN] = [d.PACKET]
                request.assert_called_once_with(root / "memory", BID, TEAM, rights, TARGET.udid)
                self.assertEqual(copies[0].path.read_bytes(), b"issued")
                self.assertTrue(all(p.path.read_bytes() == b"existing" for p in copies[1:]))
                selected = d.choose(profiles, BID, mode, TEAM, previous=old)
                self.assertTrue(selected.report()["memoryLimit"])
                self.assertEqual(selected.native, network)

    def test_denied_request_does_not_register_helpers(self):
        for repair in (False, True):
            with self.subTest(repair=repair), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                path = root / "denied"
                path.touch()
                refused = replace(managed_profiles(rights=())[0], path=root / "profiles/memory.mobileprovision")
                old = refused.grants(BID, main=True) if repair else {}
                with (patch.object(xp, "request", return_value=path) as request,
                      self.assertRaisesRegex(dc.Problem, "提高内存上限")):
                    xp.obtain(root, "companion", TARGET, BID, TEAM, [], old, lambda *a: [refused],
                              personal_only=True, repair_memory=repair)
                request.assert_called_once_with(root / "memory", BID, TEAM, {MEM: True}, TARGET.udid)

    def test_xcode_hints_ignore_malformed_ambiguous_and_conflicting_records(self):
        other = "OTHERAA456"
        def data(*items):
            return plistlib.dumps({"local-account": [{"teamID": t, "isFreeProvisioningTeam": flag}
                                                    for t, flag in items]})
        with patch.object(xp, "output", side_effect=[
                b"raw", data((TEAM, "1"), (other, True), ("bad", "1"), ("UNKNOWN001", "unknown")),
                b"raw", data((other, "0"))]):
            self.assertEqual(xp.team_hints(), ({TEAM}, {other}))
        with patch.object(xp, "output", side_effect=dc.Problem("missing")):
            self.assertEqual(xp.team_hints(), (set(), set()))

    def test_provisioning_denial_only_reports_fixed_local_instructions(self):
        for reason, label in [(b"No accounts", "Apple Accounts"), (b"Maximum number of app IDs", "额度"),
                              (b"errSecInternalComponent", "钥匙串"),
                              (b"Doesn't support Increased Memory Limit", "未获批")]:
            msg = xp.request_error(reason + b" private@example.org")
            self.assertIn(label, msg)
            self.assertNotIn("private@", msg)

    def test_fresh_apple_profile_must_really_be_personal(self):
        for kind in ("developer", "unknown"):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                path = root / "fixture"
                path.touch()
                profile = replace(fixture(host=BID, kind=kind), path=root / "profiles/memory.mobileprovision")
                with patch.object(xp, "request", return_value=path) as request, self.assertRaises(dc.Problem):
                    xp.obtain(root, "auto", TARGET, None, TEAM, [], {}, lambda *a: [profile], personal_only=True)
                request.assert_called_once()
                self.assertEqual(request.call_args.args[3], {MEM: True})

    def test_resume_partial_personal_registration_without_repeating_ids(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "fixture"
            source.touch()
            parts = [replace(p, path=source) for p in suite(host=BID)]
            recovered = [replace(p, path=root / "profiles" / (name + ".mobileprovision"))
                         for name, p in zip(("memory", "jit", "memoryhost"), parts)]
            with patch.object(xp, "request", return_value=source) as request:
                xp.obtain(root, "auto", TARGET, None, TEAM, parts[:2], {}, lambda *a: recovered, personal_only=True)
            request.assert_called_once()
            self.assertEqual(request.call_args.args[1], BID + ".MemoryHost")

    def test_personal_and_developer_requests(self):
        for developer in (True, False):
            with self.subTest(developer=developer), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                requested = []
                profiles = []

                def request(folder, bid, team, rights, udid):
                    requested.append((bid, rights))
                    folder.mkdir()
                    source = folder / "fixture"
                    source.touch()
                    p = fixture(bid[len(BID):], kind="developer" if developer else "personal",
                                rights=rights.keys() - {xp.NETWORK}, network=xp.NETWORK in rights, host=BID)
                    profiles.append(replace(p, path=root / "profiles" / (folder.name + ".mobileprovision")))
                    return source

                with patch.object(xp, "request", side_effect=request):
                    bid, team, items = xp.obtain(root, "auto", TARGET, None, TEAM, [], {}, lambda *a: profiles)
                selected = d.choose(items, bid, team=team)
                self.assertEqual(selected.native, developer)
                self.assertEqual(requested[0], (BID, {MEM: True}))
                self.assertEqual(requested[-2:], [(BID + ".JITHelper", {}), (BID + ".MemoryHost", {})])
                self.assertEqual(len(set(k for k, _ in requested)), 4 if developer else 3)
                self.assertEqual(selected.report()["extendedVA"], developer)

    def test_partial_developer_grants_do_not_force_an_unavailable_tunnel(self):
        for mode, old_vpn in (("auto", False), ("auto", True), ("embedded", False)):
            with self.subTest(mode=mode, old_vpn=old_vpn), tempfile.TemporaryDirectory() as temp:
                root = Path(temp)
                profiles = []
                old = {"application-identifier": TEAM + "." + BID, "com.apple.developer.team-identifier": TEAM,
                       "keychain-access-groups": [TEAM + "." + BID], MEM: True,
                       xp.NETWORK: xp.TUNNEL if old_vpn else []}

                def request(folder, bid, team, rights, udid):
                    self.assertNotIn(".IDeckJIT", bid)
                    folder.mkdir()
                    source = folder / "fixture"
                    source.touch()
                    p = fixture(bid[len(BID):], kind="developer", rights=(MEM,) if bid == BID else (), host=BID)
                    profiles.append(replace(p, path=root / "profiles" / (folder.name + ".mobileprovision")))
                    return source

                with patch.object(xp, "request", side_effect=request):
                    if old_vpn or mode == "embedded":
                        with self.assertRaisesRegex(dc.Problem, "内置通道"):
                            xp.obtain(root, mode, TARGET, BID, TEAM, [], old, lambda *a: profiles)
                    else:
                        bid, team, items = xp.obtain(root, mode, TARGET, BID, TEAM, [], old, lambda *a: profiles)
                        plan = d.choose(items, bid, team=team)
                        self.assertTrue(plan.report()["memoryLimit"])
                        self.assertFalse(plan.native or plan.report()["debugMemory"] or plan.report()["extendedVA"])

    def test_only_dedicated_bundle_ids(self):
        with patch.object(xp, "request", side_effect=AssertionError), self.assertRaises(dc.Problem):
            xp.obtain(Path("."), "auto", TARGET, HOST, TEAM, [], {}, None)

    def test_project_encodes_only_requested_features(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp)
            project = xp.project(path, BID, TEAM, {MEM: True})
            self.assertEqual(d.read(path / "request.entitlements"), {MEM: True})
            self.assertNotIn("NetworkExtensions", str(d.read(project / "project.pbxproj")))

    def test_process_budget_and_debug_grant_are_optional_and_typed(self):
        report = live()
        self.assertEqual(dc.validate_report(report, report["check"])["processLimitMiB"], 5840)
        for changes in (dict(processLimitMiB=True), dict(processLimitMiB=99999), dict(debugMemory=1)):
            with self.assertRaises(dc.Problem):
                dc.validate_report({**report, **changes}, report["check"])


if __name__ == "__main__":
    unittest.main()
