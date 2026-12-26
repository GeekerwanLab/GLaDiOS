# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import hashlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from Tools.Build import restore


class RestoreDigestTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.path = self.root / "sample.bin"

    def test_digest_matches_bytes(self):
        block = bytes(range(256)) * 256
        for data in (b"", b"\x00\xff\r\n", block, block + b"tail"):
            with self.subTest(size=len(data)):
                self.path.write_bytes(data)
                self.assertEqual(restore.hash_file(self.path), hashlib.sha256(data).hexdigest())

    def test_missing_and_unreadable(self):
        self.assertIsNone(restore.hash_file(self.path))
        with self.assertRaises(OSError):
            restore.hash_file(self.root)

    def test_verify_stages_and_mismatch(self):
        entries = {self.path.name: {"before": None, "after": hashlib.sha256(b"new").hexdigest()}}
        restore.verify(self.root, entries, "before")
        self.path.write_bytes(b"new")
        restore.verify(self.root, entries, "after")
        self.path.write_bytes(b"bad")
        with self.assertRaisesRegex(SystemExit, r"^after mismatch in sample\.bin$"):
            restore.verify(self.root, entries, "after")

    def test_reads_are_bounded(self):
        class BoundedReader(io.BytesIO):
            def read(self, size=-1):
                if not 0 < size <= 1024 * 1024:
                    raise AssertionError(f"unexpected read size {size}")
                return super().read(size)

        data = bytes(range(256)) * 4096 + b"tail"
        self.path.touch()
        with patch.object(Path, "open", return_value=BoundedReader(data)):
            self.assertEqual(restore.hash_file(self.path), hashlib.sha256(data).hexdigest())
