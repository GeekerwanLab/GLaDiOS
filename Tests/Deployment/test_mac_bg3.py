"""Profile separation, manifest sealing and Steam staging checks. No game required."""
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import bg3
import game
import packs
import phone
import run as lab_run
import xcode


class BG3Tests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.folder = self.base / "common" / bg3.GAME
        self.folder.mkdir(parents=True)
        self.built = self.base / "test.app"
        self.guest = self.built / "Guest"
        self.guest.mkdir(parents=True)
        self.list = self.guest / "Source.json"
        self.library = self.folder / bg3.FRAMEWORKS / "HttpClient.framework"
        self.data = self.folder / packs.DATA

    def fixture(self):
        for name, data in ((bg3.ORIGINAL, b"main program"), (packs.DATA + "Game.pak", b"abc"),
                           (packs.DATA + "Gustav.pak", b"large pak"), (packs.DATA + "Unused.bin", b"other data"),
                           (bg3.FRAMEWORKS + "HttpClient.framework/Versions/A/HttpClient", b"code")):
            path = self.folder / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        (self.library / "Versions/Current").symlink_to("A")
        (self.library / "HttpClient").symlink_to("Versions/Current/HttpClient")
        (self.folder / "outside").write_bytes(b"ignore")
        with patch.object(bg3, "verify_install"), patch.object(bg3, "CHUNK_THRESHOLD", 4):
            bg3.write_manifest(self.folder, self.list, True)
        return json.loads(self.list.read_text())

    def test_separate_targets_and_memory(self):
        cp = "com.example.ideck.native-probe-01"
        chosen = lab_run.choose_bundle("ABCDEF1234", None, True)
        self.assertIn(".ideck.maclab-bg3-", chosen)
        self.assertEqual(xcode.display_name(chosen), "GLaDiOS BG3")
        self.assertEqual(xcode.display_name(cp), "GLaDiOS Lab")
        self.assertEqual(cp, lab_run.choose_bundle("ABCDEF1234", cp, False))
        for wrong, is_bg3 in ((cp, True), (chosen, False), ("com.example.ideck", True)):
            with self.assertRaises(ValueError):
                lab_run.choose_bundle("ABCDEF1234", wrong, is_bg3)
        self.assertFalse(xcode.standard_memory(self.guest, cp))
        self.fixture()
        with self.assertRaises(ValueError):
            xcode.standard_memory(self.guest, cp)
        self.assertTrue(xcode.standard_memory(self.guest, chosen))
        with patch.object(lab_run, "WORK", self.base):
            xcode.product(self.base / chosen / "build-test", False).mkdir(parents=True)
            (self.base / chosen / "current").write_text("build-test")
            with patch.object(xcode, "verify_signature") as verify:
                self.assertNotEqual(chosen, lab_run.choose_bundle("ABCDEF1234", None, False))
                verify.assert_not_called()

    def test_does_not_launch_or_load_partial_or_different_build(self):
        manifest = self.base / "appmanifest_1086940.acf"
        for state, version in (("1026", bg3.BUILD), ("4", "0")):
            manifest.write_text(f'"appid" "1086940"\n"StateFlags" "{state}"\n'
                                f'"installdir" "{bg3.GAME}"\n"buildid" "{version}"\n')
            with patch("subprocess.run") as command, self.assertRaises(ValueError):
                bg3.verify_install(self.folder)
            command.assert_not_called()

    def test_language_depot_separate_from_strict_signature(self):
        app = self.folder / bg3.APP
        contents = app / "Contents"
        language = contents / bg3.LANGUAGE
        language.parent.mkdir(parents=True)
        language.write_bytes(b"x" * 574)
        seal = contents / "_CodeSignature/CodeResources"
        seal.parent.mkdir()
        seal.write_bytes(plistlib.dumps({"files2": {}}))
        steam = '"1419661"\n{\n"manifest" "4191530919188121973"\n}'
        with patch.object(bg3, "clone_app", side_effect=shutil.copytree) as clone, \
                patch("subprocess.run") as command:
            with self.assertRaises(ValueError):
                bg3.verify_signature(app, steam)
            with patch.object(bg3, "LANGUAGE_SHA256", game.sha256(language)):
                with self.assertRaises(ValueError):
                    bg3.verify_signature(app, "")
                clone.assert_not_called()
                command.assert_not_called()
                extra = contents / "unexpected.dylib"
                extra.write_bytes(b"unexpected")

                def check(args, check):
                    self.assertTrue(check)
                    self.assertIn("--deep", args)
                    self.assertIn("--strict", args)
                    self.assertIn("--all-architectures", args)
                    self.assertIn(bg3.DEVELOPER, args[-2])
                    snapshot = Path(args[-1])
                    self.assertNotEqual(snapshot, app)
                    self.assertFalse((snapshot / "Contents" / bg3.LANGUAGE).exists())
                    self.assertTrue(language.exists())
                    if (snapshot / "Contents" / extra.name).exists():
                        raise subprocess.CalledProcessError(1, args)
                command.side_effect = check
                with self.assertRaises(subprocess.CalledProcessError):
                    bg3.verify_signature(app, steam)
                extra.unlink()
                bg3.verify_signature(app, steam)
                self.assertEqual(command.call_count, 2)
                self.assertEqual(language.read_bytes(), b"x" * 574)

    def test_sealed_language_file_is_never_detached(self):
        app = self.folder / bg3.APP
        contents = app / "Contents"
        language = contents / bg3.LANGUAGE
        language.parent.mkdir(parents=True)
        language.write_bytes(b"signed data")
        seal = contents / "_CodeSignature/CodeResources"
        seal.parent.mkdir()
        seal.write_bytes(plistlib.dumps({"files2": {bg3.LANGUAGE: {}}}))
        with patch.object(bg3, "clone_app") as clone, patch("subprocess.run") as command:
            bg3.verify_signature(app, "")
        clone.assert_not_called()
        self.assertEqual(command.call_args.args[0][-1], str(app))
        self.assertIn("--strict", command.call_args.args[0])

    def test_manifest_restricts_data_and_preserves_framework_aliases(self):
        files = self.fixture()
        self.assertIn(bg3.ORIGINAL, files)
        self.assertIn(packs.DATA + "Unused.bin", files)
        self.assertNotIn("outside", files)
        self.assertNotIn(packs.DATA + "Gustav.pak", files)
        self.assertFalse(any("Versions/Current" in name for name in files))
        with patch.object(bg3, "verify_install"):
            profile = bg3.check_source(self.folder, self.built, files)
        self.assertEqual(len(profile["links"]), 2)
        self.assertEqual([item["name"] for item in profile["packs"]], [packs.DATA + "Gustav.pak"])
        index = self.guest / bg3.INDEX
        self.assertEqual(files[bg3.ORIGINAL]["index"], game.sha256(index))
        self.assertNotIn(str(self.base), index.read_text())
        self.assertNotIn(str(self.base), self.list.read_text())
        index.write_text("{}")
        target = Mock()
        with self.assertRaises(ValueError):
            bg3.play(target, self.folder, self.built, files, self.base, False)
        target.play.assert_not_called()

    def test_launch_preference_only_affects_the_requested_bg3_process(self):
        target = Mock()
        with patch.object(bg3, "check_source", return_value={"packs": []}):
            bg3.play(target, self.folder, self.built, {}, self.base, True)
            self.assertTrue(target.play.call_args.kwargs["direct_bg3"])
            bg3.play(target, self.folder, self.built, {}, self.base, True, launcher=True)
            self.assertFalse(target.play.call_args.kwargs["direct_bg3"])
        host = phone.Phone.__new__(phone.Phone)
        host.bundle = "com.example.ideck.native-probe-01"
        with patch.object(host, "require_install") as require, self.assertRaisesRegex(ValueError, "独立测试"):
            host.play(self.built, self.base, self.base / "log", True, direct_bg3=True)
        require.assert_not_called()
        host.bundle = "com.example.ideck.maclab-bg3-dev"
        with self.assertRaisesRegex(ValueError, "独立测试"):
            host.play(self.built, self.base, self.base / "log", True, direct_bg3=True)

    def test_manifest_receipt_binds_remote_data(self):
        old = self.fixture()
        (self.data / "Gustav.pak").write_bytes(b"large PAK")
        with patch.object(bg3, "verify_install"), patch.object(bg3, "CHUNK_THRESHOLD", 4):
            bg3.write_manifest(self.folder, self.list, True)
        new = json.loads(self.list.read_bytes())
        self.assertEqual(old[bg3.ORIGINAL]["sha256"], new[bg3.ORIGINAL]["sha256"])
        self.assertNotEqual(phone.manifest_digest(old), phone.manifest_digest(new))
        (self.data / "Game.pak").unlink()
        with self.assertRaises(ValueError):
            bg3.check_source(self.folder, self.built, new)

    def test_rejects_nonstandard_targets(self):
        self.fixture()
        link = self.library / "Versions/Current"
        link.unlink()
        link.symlink_to(self.base)
        with self.assertRaises(ValueError):
            bg3.inventory(self.folder)
        link.unlink()
        link.symlink_to("A")
        (self.data / "bad.pak").symlink_to(self.base)
        with self.assertRaises(ValueError):
            bg3.inventory(self.folder)

    @patch("time.sleep", return_value=None)
    def test_capacity_requires_fresh_report_and_backup_exclusion(self, sleep):
        target = Mock()
        target.launch.return_value = 302
        target.read_file.return_value = b'{"pid":301,"free":50000000000,"excluded":true}'
        with self.assertRaisesRegex(ValueError, "存储报告"):
            bg3.capacity(target)
        target.read_file.side_effect = [b'{}', b'{"pid":302,"free":100,"excluded":false}',
                                        b'{"pid":302,"free":-1,"excluded":true}',
                                        b'{"pid":302,"free":1048576,"excluded":true}']
        with self.assertRaisesRegex(ValueError, "系统备份"):
            bg3.capacity(target)
        with self.assertRaisesRegex(ValueError, "空间数据"):
            bg3.capacity(target)
        self.assertEqual(bg3.capacity(target), 1048576)
        target.upload.assert_not_called()

    def test_copy_limits_and_file_digests_before_upload(self):
        files = self.fixture()
        target = Mock()
        target.launch.return_value = 301
        target.read_file.return_value = b'{"pid":301,"free":1024,"excluded":true}'
        with patch.object(bg3, "verify_install"), patch("time.sleep"):
            with self.assertRaises(ValueError):
                bg3.copy(target, self.folder, self.built, files)
            target.upload.assert_not_called()
            target.read_file.return_value = json.dumps({"pid": 301, "free": 50 << 30, "excluded": True}).encode()
            (self.data / "Game.pak").write_bytes(b"BAD")
            with self.assertRaises(ValueError):
                bg3.copy(target, self.folder, self.built, files)
            target.upload.assert_not_called()
            (self.data / "Game.pak").write_bytes(b"abc")

            def uploaded(source, name, **kwargs):
                self.assertEqual(name, bg3.GAME + "/" + bg3.APP)
                self.assertFalse(any(x.is_symlink() for x in source.rglob("*")))
                self.assertFalse((source / "Contents/Data/Gustav.pak").exists())
                self.assertTrue((source / "Contents/Data/Game.pak").exists())
            target.upload.side_effect = uploaded
            bg3.copy(target, self.folder, self.built, files)
            target.upload.assert_called_once()
            target.verify.assert_called_once_with(files)

    def test_bg3_project_embeds_only_signed_manifest_and_runtime(self):
        self.fixture()
        bundle = lab_run.choose_bundle("ABCDEF1234", None, True)
        sdk = self.base / "sdk"
        (sdk / "runtime").mkdir(parents=True)
        (self.built / "Frameworks").mkdir()
        project = xcode.generate(self.base / "xcode", sdk, self.built, bundle, "ABCDEF1234")
        objects = plistlib.loads((project / "project.pbxproj").read_bytes())["objects"].values()
        included = {Path(obj["path"]).name for obj in objects if obj["isa"] == "PBXFileReference"}
        self.assertEqual(included, {
            "DeckLab.m", "DeckPacks.m", "Guest", xcode.NAME + ".app",
            "DeckLanguage.swift", "DeckPalette.swift", "DeckKit.swift", "DeckPlayBar.swift", "DeckSessionLayout.swift", "DeckMacInput.swift",
            "DeckPadRoster.swift", "DeckPhysicalPad.swift",
            "DeckDisplayPolicy.swift", "DeckSession.swift", "DeckTouch.swift", "TouchGamepad.swift",
            "DeckStick.swift", "DeckPadSurface.swift", "DeckPadLayout.swift", "DeckStickSettings.swift",
            "DeckRaceLayout.swift", "DeckRaceOverlay.swift", "DeckRacing.swift", "DeckRaceSettings.swift", "DeckRaceInput.swift",
            "DeckPointer.swift", "DeckPointerInput.swift", "DeckPointerSettings.swift",
            "DeckCRPG.swift", "DeckCRPGControls.swift",
            "BCDFloatingStick.swift", "BCDTouchCore.swift", "BCDTouchLook.swift", "BCDTouchLookViews.swift",
            "BCDTouchControls.swift", "BCDTouchLayouts.swift", "TouchControlPresets.swift",
            "BCDTouchLive.swift", "ContentView.swift",
        })
        self.assertEqual(plistlib.loads((project.parent / "Lab.entitlements").read_bytes()), {})


if __name__ == "__main__":
    unittest.main()
