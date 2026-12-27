# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Keep language mismatches separate from file panel UI failures."""
from contextlib import redirect_stderr
import io
from pathlib import Path
import plistlib
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

from Tests.Simulator import controller


class FileFilterArguments(unittest.TestCase):
    def test_language_is_checked_before_contacting_the_simulator(self):
        script = Path(controller.__file__).with_name("file_filter.py")
        info = dict(CFBundleIdentifier=controller.APP_ID, CFBundleExecutable="GLaDiOSPreview",
                    CFBundleSupportedPlatforms=["iPhoneSimulator"], CFBundleDevelopmentRegion="zh-Hans")
        with tempfile.TemporaryDirectory() as app, patch.dict(sys.modules, {"controller": controller}):
            argv = [str(script), "--device", "offline", "--app", app, "--language", "en"]
            plist = Path(app) / "Info.plist"
            plist.write_bytes(plistlib.dumps(dict(info, CFBundleLocalizations=["zh-Hans"])))
            error = io.StringIO()
            with patch.object(sys, "argv", argv), patch.object(controller, "sim") as sim:
                with redirect_stderr(error), self.assertRaises(SystemExit) as exit_code:
                    runpy.run_path(str(script), run_name="__main__")
                self.assertEqual(exit_code.exception.code, 2)
                self.assertIn("does not support --language en", error.getvalue())
                sim.assert_not_called()

                plist.write_bytes(plistlib.dumps(dict(info, CFBundleLocalizations=["zh-Hans", "en"])))
                sim.return_value = '{"devices": {}}'
                with self.assertRaisesRegex(AssertionError, "Booted simulator only"):
                    runpy.run_path(str(script), run_name="__main__")
                sim.assert_called_once_with("list", "devices", "booted", "-j")
