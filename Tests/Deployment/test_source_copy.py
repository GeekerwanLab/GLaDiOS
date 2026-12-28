# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import os
import shutil
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from Runtime.Base import apply_source


class SourceCopyTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.source = self.root / "source"
        self.fex = self.source / "FEX"
        (self.fex / ".git").mkdir(parents=True)
        (self.source / ".git").write_text("worktree")
        (self.source / "LICENSE").write_text("upstream")
        self.input = self.fex / "测试 文件"
        self.input.write_bytes(b"unmodified")
        self.input.chmod(0o755)
        os.utime(self.input, (1234567890, 1234567890))
        (self.fex / "link").symlink_to(self.input.name)

    def stage(self, name, wow=False):
        output = self.root / name
        args = SimpleNamespace(copy_to=output, wow=wow)
        apply_source.apply(self.source, args, {}, [], {}, {})
        return output

    def test_full_and_wow_are_independent_copies(self):
        full = self.stage("full")
        wow = self.stage("wow", wow=True)
        self.assertTrue((full / "LICENSE").is_file())
        self.assertEqual(list(wow.iterdir()), [wow / "FEX"])
        for output in (full, wow):
            self.assertFalse((output / ".git").exists())
            self.assertFalse((output / "FEX/.git").exists())
            self.assertEqual(os.readlink(output / "FEX/link"), self.input.name)
            target = output / "FEX" / self.input.name
            self.assertFalse(self.input.samefile(target))
            self.assertEqual(target.stat().st_mode, self.input.stat().st_mode)
            self.assertEqual(target.stat().st_mtime_ns, self.input.stat().st_mtime_ns)
            self.assertEqual(target.read_bytes(), b"unmodified")
            target.write_bytes(b"patch")
        self.assertEqual(self.input.read_bytes(), b"unmodified")

    def test_plain_files_are_cloned_without_recopying(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="darwin")), patch("ctypes.CDLL") as lib:
            lib.return_value.listxattr.return_value = 0
            clone = lib.return_value.clonefile
            clone.return_value = 0
            target = self.root / "result"
            with patch.object(shutil, "copy2") as fallback:
                self.assertEqual(apply_source.source_copier()(self.input, target), target)
                clone.assert_called_once_with(os.fsencode(self.input), os.fsencode(target), 3)
                fallback.assert_not_called()

    def test_unsupported_clone_falls_back_once_per_tree(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="darwin")), patch("ctypes.CDLL") as lib:
            lib.return_value.listxattr.return_value = 0
            clone = lib.return_value.clonefile
            clone.return_value = -1
            for name in ("one", "two"):
                output = self.stage(name)
                self.assertEqual((output / "LICENSE").read_text(), "upstream")
                self.assertEqual((output / "FEX" / self.input.name).read_bytes(), b"unmodified")
            self.assertEqual(clone.call_count, 2)

    def test_failed_clone_does_not_overwrite_an_unexpected_destination(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="darwin")), patch("ctypes.CDLL") as lib:
            lib.return_value.listxattr.return_value = 0
            lib.return_value.clonefile.return_value = -1
            target = self.root / "occupied"
            target.write_bytes(b"other")
            with self.assertRaises(FileExistsError):
                apply_source.source_copier()(self.input, target)
            self.assertEqual(target.read_bytes(), b"other")

    def test_copy_errors_do_not_publish_an_incomplete_tree(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="linux")):
            self.assertIs(apply_source.source_copier(), shutil.copy2)
            with patch.object(shutil, "copy2", side_effect=OSError("disk full")):
                with self.assertRaisesRegex(shutil.Error, "disk full"):
                    self.stage("failed")
        self.assertEqual(list(self.root.iterdir()), [self.source])

    def test_extended_attributes_and_failed_probes_use_copy2(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="darwin")), patch("ctypes.CDLL") as lib:
            lib.return_value.listxattr.side_effect = [8, -1]
            copy = apply_source.source_copier()
            for name in ("tagged", "unknown"):
                target = self.root / name
                copy(self.input, target)
                self.assertEqual(target.read_bytes(), b"unmodified")
            lib.return_value.clonefile.assert_not_called()

    def test_missing_clone_api(self):
        with patch.object(apply_source, "sys", SimpleNamespace(platform="darwin")), patch("ctypes.CDLL", return_value=object()):
            self.assertIs(apply_source.source_copier(), shutil.copy2)
