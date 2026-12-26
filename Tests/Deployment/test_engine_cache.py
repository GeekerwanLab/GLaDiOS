"""Offline tests with a synthetic engine archive. No private build inputs required."""
import hashlib
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
try:
    import engine_cache as cache
finally:
    sys.path.pop(0)


class EngineCacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.native = self.root / "native"
        self.native.mkdir()
        self.archive = self.root / cache.FILENAME

    def fixture(self, extra=None, symlink=False):
        with zipfile.ZipFile(self.archive, "x") as zip_file:
            for name in cache.FILES:
                info = zipfile.ZipInfo(name)
                kind = stat.S_IFLNK if symlink and name == cache.FILES[-1] else stat.S_IFREG
                info.external_attr = (kind | 0o600) << 16
                zip_file.writestr(info, name.encode())
            if extra:
                zip_file.writestr(extra, b"unexpected")
        data = self.archive.read_bytes()
        fixture = patch.multiple(cache, SIZE=len(data), SHA256=hashlib.sha256(data).hexdigest())
        fixture.start()
        self.addCleanup(fixture.stop)

    def test_install_exact_allowlist(self):
        self.fixture()
        cache.install(self.archive, self.native)
        files = {str(p.relative_to(self.native)): p.read_text()
                 for p in self.native.rglob("*") if p.is_file()}
        self.assertEqual(files, {name: name for name in cache.FILES})

    def test_wrong_hash(self):
        self.fixture()
        data = self.archive.read_bytes()
        self.archive.write_bytes(b"x" + data[1:])
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            cache.install(self.archive, self.native)
        self.assertFalse(any(self.native.iterdir()))

    def test_extra_entry(self):
        self.fixture(extra="../outside")
        with self.assertRaisesRegex(ValueError, "entries"):
            cache.install(self.archive, self.native)
        self.assertFalse((self.root / "outside").exists())
        self.assertFalse(any(self.native.iterdir()))

    def test_archived_symlink(self):
        self.fixture(symlink=True)
        with self.assertRaisesRegex(ValueError, "regular file"):
            cache.install(self.archive, self.native)
        self.assertFalse(any(self.native.iterdir()))

    def test_linked_tree(self):
        self.fixture()
        (self.native / "FEX").symlink_to(self.root, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "directory"):
            cache.install(self.archive, self.native)
        self.assertFalse((self.native / "app").exists())
        self.assertFalse((self.root / "build-ios").exists())

    def test_existing_file(self):
        self.fixture()
        keep = self.native / cache.FILES[-1]
        keep.parent.mkdir(parents=True)
        keep.write_bytes(b"original")
        with self.assertRaisesRegex(ValueError, "occupied"):
            cache.install(self.archive, self.native)
        self.assertEqual(keep.read_bytes(), b"original")
        self.assertFalse((self.native / "app").exists())
