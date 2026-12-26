# SPDX-License-Identifier: GPL-3.0-only
import csv
import hashlib
import json
from pathlib import Path
import stat
import tempfile
import unittest
import warnings
import zipfile

from Tools.Diagnostics.payload_inventory import PREFIX, inventory, payload, write_report


class PayloadInventoryTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.stock = self.root / "stock"
        (self.stock / "app/Madeira").mkdir(parents=True)
        self.ipa = self.root / "current.ipa"

    def test_content_can_move_and_repeat_across_archives(self):
        data = b"sample" * 200000
        sha = hashlib.sha256(data).hexdigest()
        for name in ["a", "b", "sub,dir"]:
            (self.stock / name).write_bytes(data)
        (self.stock / "same-size").write_bytes(b"-" * len(data))
        (self.stock / "empty").touch()
        previous = self.root / "old.ipa"
        with zipfile.ZipFile(previous, "w") as archive:
            archive.writestr(PREFIX + "other", data)
            archive.writestr(PREFIX + "empty", b"")
        with zipfile.ZipFile(self.ipa, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("unrelated", data)
            archive.writestr(PREFIX + "PlugIns/demo.appex/helper", data)
            archive.writestr(PREFIX + "empty", b"")
            archive.writestr(PREFIX + "other", b"new")
        rows = list(inventory(self.ipa, self.stock, previous))
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0], ("PlugIns/demo.appex/helper", len(data), sha,
                                   ["a", "b", "sub,dir"], ["other"]))
        self.assertEqual([row[3:] for row in rows[1:]], [([], []), ([], [])])

    def test_skip_links_and_write_new_files_only(self):
        outside = self.root / "elsewhere"
        outside.mkdir()
        (outside / "a").write_bytes(b"same")
        (self.stock / "linked").symlink_to(outside / "a")
        (self.stock / "external").symlink_to(outside, target_is_directory=True)
        with zipfile.ZipFile(self.ipa, "w") as archive:
            link = zipfile.ZipInfo(PREFIX + "skip")
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, b"same")
            archive.writestr(PREFIX + "=formula", b"same")
        rows = list(inventory(self.ipa, self.stock))
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][3:], ([], []))
        csv_path = self.root / "new.csv"
        write_report(csv_path, rows)
        with csv_path.open(encoding="utf-8-sig") as stream:
            _, row = csv.reader(stream)
        self.assertEqual(row[0], "'=formula")
        self.assertEqual(json.loads(row[3]), [])
        with self.assertRaises(FileExistsError):
            write_report(csv_path, rows)

    def test_ambiguous_archives_fail(self):
        for paths in [("other",), (PREFIX + "x", PREFIX + "x"), (PREFIX + "../abc",),
                      (PREFIX + "/etc/passwd",), (PREFIX + "dir\\name",)]:
            with self.subTest(paths=paths), warnings.catch_warnings():
                warnings.simplefilter("ignore", UserWarning)
                with zipfile.ZipFile(self.ipa, "w") as archive:
                    for name in paths:
                        archive.writestr(name, b"data")
                with self.assertRaises(ValueError):
                    payload(self.ipa)
