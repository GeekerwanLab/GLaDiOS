"""Offline checks for the developer-only Mac binary test host."""
import hashlib
import io
import json
from pathlib import Path
import plistlib
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/MacLab"))
import game
import phone
import prepare
import run as lab_run
import xcode
import controls
from Tests.MacLab import compare


class MacLabTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)

    def fixture(self):
        for section in game.SECTIONS:
            (self.folder / section).mkdir()
        paths = [game.ORIGINAL, Path("archive/Mac/content/basegame_2_mainmenu.archive")]
        for name in paths:
            path = self.folder / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"fixture")
        return paths

    def test_manifest_is_relative_and_scoped_to_install(self):
        paths = self.fixture()
        (self.folder / "unrelated").write_bytes(b"unrelated")
        with patch.object(game, "check_game"):
            result = game.manifest(self.folder)
        self.assertEqual(set(result), {p.as_posix() for p in paths})
        self.assertNotIn(str(self.folder), json.dumps(result))
        for item in result.values():
            self.assertEqual(item, {"size": 7, "sha256": hashlib.sha256(b"fixture").hexdigest()})

    def test_installation_must_be_complete_and_not_follow_links(self):
        self.fixture()
        (self.folder / game.ORIGINAL).unlink()
        with patch.object(game, "check_game"), self.assertRaises(ValueError):
            game.manifest(self.folder)
        (self.folder / game.ORIGINAL).symlink_to(Path("..") / "Info.plist")
        with self.assertRaises(ValueError):
            game.enumerate_files(self.folder)

    def test_rejects_stale_or_partial_device_reports(self):
        files = {"file": {"size": 9}}
        receipt = dict(full=True, time=10, sha=1, size=1, bytes=9, source=phone.manifest_digest(files))
        self.assertTrue(phone.check_receipt(receipt, files, 9))
        for key, value in (("time", 9), ("bytes", 8), ("sha", 0), ("size", 2), ("full", False), ("source", "stale")):
            self.assertFalse(phone.check_receipt({**receipt, key: value}, files, 9))

    def test_play_refuses_different_manifest_before_debug_launch(self):
        app = self.folder / "Test.app"
        (app / "Guest").mkdir(parents=True)
        (app / "Guest/Source.json").write_text('{"item":{"size":9}}')
        target = phone.dc.Target("local", "test", "iPhone", "27", "wired", True, "enabled")
        with patch.object(phone.dc, "connected", return_value=[target]):
            host = phone.Phone("auto", "com.example.ideck.maclab-01")
        other = dict(full=True, time=10, sha=1, size=1, bytes=9,
                     source=phone.manifest_digest({"other": {"size": 9}}))
        with patch.object(host, "require_install"), patch.object(host, "launch") as launch, \
                patch.object(host, "read_file", return_value=json.dumps(other).encode()):
            with self.assertRaises(ValueError):
                host.play(app, self.folder, self.folder / "log", True)
            launch.assert_not_called()

    def test_bundle_and_device_are_scoped(self):
        phone.check_bundle("com.example.ideck.maclab-01")
        for other in ("com.example.ideck", "com.example.ideck.maclab", "com.example.other",
                      "com.example.ideck.maclab-a/../other", "com.example.ideck.maclab-01\n"):
            with self.assertRaises(ValueError):
                phone.check_bundle(other)
        device = phone.dc.Target("local", "test", "iPhone", "27", "wired", True, "enabled")
        with patch.object(phone.dc, "connected", return_value=[device]):
            host = phone.Phone("auto", "com.example.ideck.maclab-01")
        with patch.object(phone.dc, "control", return_value={"apps": [
                dict(bundleIdentifier=host.bundle, name="Other", builtByDeveloper=True)]}):
            with self.assertRaises(ValueError):
                host.installed()

    def archive(self, name, symlink=False):
        path = self.folder / "data.tar"
        with tarfile.open(path, "w") as output:
            item = tarfile.TarInfo(name)
            item.size = 1
            if symlink:
                item.type = tarfile.SYMTYPE
                item.linkname = "/tmp/unrelated"
            output.addfile(item, io.BytesIO(b"x"))
        return path

    def test_pinned_archive_rejects_traversal_and_links(self):
        root = self.folder / "sdk"
        for archive, link in (("version/runtime/../../other", False), ("version/runtime/link", True)):
            with self.assertRaises(ValueError):
                prepare.unpack(self.archive(archive, link), root, ("runtime/",))
        prepare.unpack(self.archive("version/runtime/allowed"), root, ("runtime/",))
        self.assertEqual((root / "runtime/allowed").read_bytes(), b"x")
        self.assertFalse((self.folder / "other").exists())

    def test_cached_inputs_need_a_matching_sha(self):
        target = self.folder / "source"
        target.write_bytes(b"wrong")
        expected = hashlib.sha256(b"source").hexdigest()
        with patch.dict(prepare.SOURCES, {"source": ("https://example.invalid", expected)}):
            with patch.object(prepare, "urlopen", return_value=io.BytesIO(b"invalid")), self.assertRaises(ValueError):
                prepare.fetch(self.folder, "source")
            self.assertEqual(target.read_bytes(), b"wrong")
            with patch.object(prepare, "urlopen", return_value=io.BytesIO(b"source")):
                self.assertEqual(prepare.fetch(self.folder, "source"), target)
            with patch.object(prepare, "urlopen", side_effect=AssertionError):
                self.assertEqual(prepare.fetch(self.folder, "source"), target)

    def test_menu_requires_visual_confirmation(self):
        self.assertEqual(lab_run.summarize("rich presence: MainMenu"), [])
        summary = lab_run.summarize(
            "[native] arena ready base=0x10\\n"
            "[native] all 53 initializers returned; entering original main=0x11\\n"
            "[ak] Metal drawable 1 acquired: 640x360 format=80\\n"
            "[deck] game returned ok=0")
        self.assertEqual(len(summary), 4)
        self.assertIn("53", summary[1])
        self.assertIn("停止", summary[-1])
        self.assertNotIn("主菜单", "".join(summary))
        launcher = ("[deck] launch scene=1 active=0\n[ak] Modal window ready: LariWindow\n"
                    "[S_API FAIL] SteamAPI_Init() failed; ipcserver init failed .\n")
        self.assertEqual(len(lab_run.summarize(launcher)), 3)
        self.assertIn("系统提示", lab_run.summarize(launcher)[-1])
        self.assertEqual(len(lab_run.summarize(launcher + "[deck] active scene\n")), 2)

    def test_file_shader_results_report_only_requested_libraries(self):
        log = "[ak] Metal file Core.metallib (mapped): loaded, error=(null)/0\n" * 2
        log += "[ak] Metal file Materials.metallib (mapped): failed, error=MTLLibraryErrorDomain/1\n"
        self.assertIn("1/2", " ".join(lab_run.summarize(log)))

    def test_classic_tables_include_weak_and_lazy_binds_exactly_once(self):
        rows = (b"Rebase table:\n__DATA __data 0x1000 pointer\n"
                b"Bind table:\n__DATA __got 0x2000 pointer\n"
                b"Lazy bind table:\n__DATA __la_symbol_ptr 0x3000 libSystem\n"
                b"Weak bind table:\n__DATA __data 0x4000 pointer\n")
        with patch.object(compare.subprocess, "Popen") as popen:
            process = popen.return_value.__enter__.return_value
            process.returncode = 0
            process.stdout = io.BytesIO(rows)
            image = Path("Guest")
            self.assertEqual(compare.classic_counts(image), (1, 3))
            for broken in (rows.split(b"Weak bind table:")[0], rows + b"Bind table:\n", b"__DATA\n" + rows):
                process.stdout = io.BytesIO(broken)
                with self.assertRaises(ValueError):
                    compare.classic_counts(image)
            process.stdout = io.BytesIO(rows)
            process.returncode = 1
            with self.assertRaises(ValueError):
                compare.classic_counts(image)

    def test_input_receipt_must_match_and_transport_error_never_repeats_press(self):
        target = Mock()
        stamp = 1800123456789000000
        target.upload.side_effect = phone.dc.Problem("transport")
        target.read_file.side_effect = [b"1700123456789000000:ok", f"{stamp}:ok".encode()]
        with patch.object(lab_run.time, "sleep"), patch.object(lab_run.time, "time_ns", return_value=stamp):
            self.assertEqual(lab_run.request_once(target, "space"), str(stamp))
        self.assertEqual(target.read_file.call_count, 2)
        target.upload.assert_called_once()

    def test_unavailable_or_stale_input_cannot_be_reported_as_delivered(self):
        target = Mock()
        with patch.object(lab_run.time, "sleep"), patch.object(lab_run.time, "time_ns", return_value=1800123456789000000):
            for response in (b"1800123456789000000:unavailable", b"1800123456789000000:inactive",
                             b"1700123456789000000:ok"):
                target.read_file.return_value = response
                with self.assertRaises(RuntimeError):
                    lab_run.diagnostic(target, "scroll-down", self.folder)
        self.assertEqual(target.upload.call_count, 3)
        with self.assertRaises(ValueError):
            lab_run.diagnostic(target, "arbitrary-key", self.folder)
        self.assertEqual(target.upload.call_count, 3)

    def test_window_and_metal_frame_use_distinct_complete_pngs(self):
        stamp = 1800123456789000000
        partial = b"\x89PNG\r\n\x1a\n"
        for action in ("window", "frame"):
            with self.subTest(action=action):
                target = Mock()
                complete = partial + action.encode() + b"IEND\xaeB\x60\x82"
                target.read_file.side_effect = [f"{stamp}:ok".encode(), partial, complete]
                with patch.object(lab_run.time, "sleep"), patch.object(lab_run.time, "time_ns", return_value=stamp):
                    lab_run.diagnostic(target, action, self.folder)
                self.assertEqual((self.folder / f"{action}-{stamp}.png").read_bytes(), complete)
                self.assertEqual([c.args[0] for c in target.read_file.call_args_list],
                                 ["Lab.reply"] + [f"native-{action}-{stamp}.png"] * 2)

    def test_click_is_one_point_in_a_local_window_image_only(self):
        stamp = "1800123456789000000"
        name = f"window-{stamp}.png"
        target = Mock()
        with self.assertRaises(ValueError):
            lab_run.diagnostic(target, "click", self.folder, f"{name}:4:9")
        path = self.folder / name
        path.write_bytes(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + (40).to_bytes(4, "big") + (20).to_bytes(4, "big"))
        for bad in (None, f"../{name}:1:1", f"frame-{stamp}.png:1:1", f"{name}:-1:2",
                    f"{name}:2:20", f"{name}:40:2", f"{name}:1:1\n", f"{name}:2:3:4"):
            with self.assertRaises(ValueError):
                lab_run.diagnostic(target, "click", self.folder, bad)
        target.upload.assert_not_called()
        with patch.object(lab_run, "request_once") as send:
            lab_run.diagnostic(target, "click", self.folder, f"{name}:39:19")
            send.assert_called_once_with(target, f"click:{stamp}:39:19")

    def test_reuses_only_one_matching_lab(self):
        first = lab_run.default_bundle("TEAMABC123", self.folder)
        phone.check_bundle(first)
        self.assertEqual(first, lab_run.default_bundle("TEAMABC123", self.folder))
        self.assertNotEqual(first, lab_run.default_bundle("TEAMABC124", self.folder))
        self.assertNotIn("TEAMABC123", first)
        for name in ("com.example.ideck", "com.example.ideck.maclab-one"):
            xcode.product(self.folder / name / "build-item", False).mkdir(parents=True)
            (self.folder / name / "current").write_text("build-item")
        with patch.object(xcode, "verify_signature") as check:
            self.assertEqual(lab_run.default_bundle("TEAMABC123", self.folder), "com.example.ideck.maclab-one")
            check.assert_called_once()
            name = "com.example.ideck.maclab-two"
            xcode.product(self.folder / name / "build-item", False).mkdir(parents=True)
            (self.folder / name / "current").write_text("build-item")
            with self.assertRaises(ValueError):
                lab_run.default_bundle("TEAMABC123", self.folder)
        with patch.object(xcode, "verify_signature", side_effect=ValueError):
            self.assertEqual(lab_run.default_bundle("TEAMABC123", self.folder), first)

    def test_control_source_boundaries_fail_closed(self):
        source = ("// notice\nimport Foundation\nstruct BCDTouchLayer {\n"
                  "    private weak var input: BCDTouchInput?\n"
                  "    self?.input?.send(event)\n"
                  "        guard finger == nil, let touch = touches.first else { return }\n"
                  "        guard let finger, let touch = touches.first(where: { ObjectIdentifier($0) == finger }) else { return }\n"
                  "    var body: some View {\n        ZStack(alignment: .topLeading) {\n"
                  "            if editing, let arranging {}\n        }\n    }\n}\n"
                  "@MainActor protocol BCDTouchInput: AnyObject {\n    func send(_ event: BCDTouchEvent)\n}\n"
                  "@MainActor protocol BCDTouchArranging: AnyObject {}\n"
                  "for g in s.gestureRecognizers ?? [] { g.delaysTouchesBegan = false }\n"
                  "text(words, box: size.height * 1.05)\n"
                  "text(name, box: size.height * 1.05)\n"
                  "Text(name).foregroundStyle(Color.white.opacity(0.95 * opacity))\n"
                  "// MARK: - The bar over a game outside the library\nstruct SecondBar {}\n")
        output = controls.extract("BCDTouchControls", source)
        self.assertIn("// notice", output)
        self.assertIn("struct BCDTouchLayer", output)
        self.assertIn("DeckPadAreas.presented", output)
        self.assertIn("where !g.deckReservesMenuTouches", output)
        self.assertIn("diameter: CGFloat, follow: Bool", output)
        self.assertNotIn("struct SecondBar", output)
        self.assertEqual(output.count("AnyObject, Sendable"), 2)
        for wrong in ("", source + source, source.replace("BCDTouchInput", "GuestOnly")):
            with self.assertRaises(ValueError):
                controls.extract("BCDTouchControls", wrong)
        with self.assertRaises(ValueError):
            controls.extract("TouchGamepad", "struct TouchPadSurface: UIViewRepresentable {}")

    def test_project_only_embeds_compatibility_code(self):
        sdk = self.folder / "sdk"
        (sdk / "runtime").mkdir(parents=True)
        (sdk / "runtime/Guest.c").touch()
        (sdk / "runtime/Unexpected.bin").touch()
        adapters = self.folder / "adapters"
        (adapters / "Frameworks").mkdir(parents=True)
        (adapters / "Frameworks/akAppKit.dylib").touch()
        project = xcode.generate(self.folder / "project", sdk, adapters, "com.example.ideck.maclab-01", "TEAM")
        objects = plistlib.loads((project / "project.pbxproj").read_bytes())["objects"].values()
        self.assertNotIn("PBXShellScriptBuildPhase", {o["isa"] for o in objects})
        names = {Path(o["path"]).name for o in objects if o["isa"] == "PBXFileReference"}
        self.assertTrue({"DeckPlayBar.swift", "DeckDisplayPolicy.swift", "BCDTouchControls.swift",
                         "TouchGamepad.swift", "TouchControlPresets.swift", "DeckTouch.swift"} <= names)
        self.assertEqual(names, {"Guest.c", "DeckLab.m", "Guest", "akAppKit.dylib", xcode.NAME + ".app"} |
                         {p.name for p in controls.swift_files(project.parent)})
        self.assertNotIn("DeckPacks.m", names)
        ent = plistlib.loads((project.parent / "Lab.entitlements").read_bytes())
        self.assertEqual(set(ent), set(xcode.ENTITLEMENTS))


if __name__ == "__main__":
    unittest.main()
