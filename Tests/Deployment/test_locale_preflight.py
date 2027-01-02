# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Validate both language directories before changing any staged files."""
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
from locale_resources import PURPOSES, language_resources


class LocalePreflightTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name)
        self.settings = self.app / "Settings.bundle"
        self.info = self.app / "Info.plist"
        self.labels = self.app / "zh-Hans.lproj/InfoPlist.strings"
        self.root = self.settings / "zh-Hans.lproj/Root.strings"
        for path, table in (
            (self.info, {"NSLocalNetworkUsageDescription": "Local network"}),
            (self.app / "en.lproj/InfoPlist.strings", {"X": "Example"}),
            (self.labels, {"X": "示例", "NSLocalNetworkUsageDescription": "本地网络",
                           "NSPhotoLibraryAddUsageDescription": "相册"}),
            (self.app / "en.lproj/Localizable.strings", {}),
            (self.app / "zh-Hans.lproj/Localizable.strings", {"Play": "开始游戏"}),
            (self.settings / "en.lproj/Root.strings", {"ABC": "Settings"}),
            (self.root, {"ABC": "设置"}),
        ):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(plistlib.dumps(table))

    def snapshot(self):
        return {p.relative_to(self.app): p.read_bytes() if p.is_file() else None
                for p in self.app.rglob("*")}

    def assert_rejected(self, error, message):
        before = self.snapshot()
        with self.assertRaisesRegex(error, message):
            language_resources(self.app)
        self.assertEqual(self.snapshot(), before)

    def test_missing_settings_key_preserves_host_checks_on_retry(self):
        self.root.write_bytes(plistlib.dumps({}))
        self.assert_rejected(ValueError, "Missing keys: .*ABC")

        self.root.write_bytes(plistlib.dumps({"ABC": "设置"}))
        self.labels.write_bytes(plistlib.dumps({"NSLocalNetworkUsageDescription": "本地网络"}))
        self.assert_rejected(ValueError, "Missing keys: .*X")

    def test_missing_fallback_without_english_root(self):
        self.root.unlink()
        (self.settings / "en.lproj/Root.strings").unlink()
        self.assert_rejected(FileNotFoundError, "Root.strings")

    def test_unknown_settings_asset_preserves_inputs(self):
        (self.settings / "en.lproj/Extra.plist").write_bytes(plistlib.dumps({}))
        self.assert_rejected(ValueError, "Unknown language asset")

    def test_failed_fallback_copy_preserves_validation_tables(self):
        before = self.snapshot()
        with patch("shutil.copyfile", side_effect=OSError("copy failed")):
            with self.assertRaisesRegex(OSError, "copy failed"):
                language_resources(self.app)
        self.assertEqual(self.snapshot(), before)
        self.assertTrue((self.settings / "en.lproj/Root.strings").is_file())
        language_resources(self.app)
        self.assertEqual((self.settings / "Root.strings").read_bytes(), (self.settings / "en.lproj/Root.strings").read_bytes())

    def test_invalid_english_only_key_does_not_get_replaced(self):
        target = self.app / "en.lproj/Localizable.strings"
        target.write_bytes(plistlib.dumps({"Absent": "Absent"}))
        self.assert_rejected(ValueError, "Missing keys: .*Absent")

    def test_bad_chinese_format_preserves_inputs(self):
        target = self.app / "zh-Hans.lproj/Localizable.strings"
        target.write_bytes(plistlib.dumps({"Play %@": "开始游戏"}))
        self.assert_rejected(ValueError, "Unmatched format")

    def test_valid_tables(self):
        language_resources(self.app)
        self.assertEqual(plistlib.loads(self.info.read_bytes()), {
            "NSLocalNetworkUsageDescription": PURPOSES["NSLocalNetworkUsageDescription"],
            "NSMotionUsageDescription": PURPOSES["NSMotionUsageDescription"],
            "CFBundleDevelopmentRegion": "en",
            "CFBundleLocalizations": ["en", "zh-Hans"],
        })
        self.assertIn("方向盘", plistlib.loads(self.labels.read_bytes())["NSMotionUsageDescription"])
        for root in (self.app, self.settings):
            for lang in ("en", "zh-Hans"):
                self.assertTrue((root / (lang + ".lproj")).is_dir())
        self.assertEqual(plistlib.loads((self.app / "en.lproj/InfoPlist.strings").read_bytes())["X"], "Example")
        before = self.snapshot()
        language_resources(self.app)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual((self.settings / "Root.strings").read_bytes(), (self.settings / "en.lproj/Root.strings").read_bytes())
