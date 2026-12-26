"""Offline tests with a synthetic engine archive. No private build inputs required."""
from contextlib import contextmanager
import errno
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
        self.root = Path(temp.name).resolve()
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
        self.assert_install_succeeds()

    def assert_install_succeeds(self):
        cache.install(self.archive, self.native)
        files = {str(p.relative_to(self.native)): p.read_text()
                 for p in self.native.rglob("*") if p.is_file()}
        self.assertEqual(files, {name: name for name in cache.FILES})

    def test_partial_write_can_retry(self):
        self.fixture()
        first, second = (self.native / name for name in cache.FILES[:2])
        failure = OSError(errno.ENOSPC, "disk full")
        copy = cache.shutil.copyfileobj

        def fail_second(src, dst):
            if Path(dst.name) == second:
                self.assertEqual(first.read_text(), cache.FILES[0])
                dst.write(src.read(3))
                raise failure
            copy(src, dst)

        with patch.object(cache.shutil, "copyfileobj", fail_second):
            with self.assertRaises(OSError) as raised:
                cache.install(self.archive, self.native)
        self.assertIs(raised.exception, failure)
        self.assertFalse(first.exists())
        self.assertFalse(second.exists())
        self.assert_install_succeeds()

    def fail_on_close(self, target, failure):
        original_open = Path.open

        @contextmanager
        def fail_close(path, *args, **kwargs):
            try:
                with original_open(path, *args, **kwargs) as stream:
                    yield stream
            finally:
                if path == target:
                    raise failure

        return patch.object(Path, "open", fail_close)

    def test_close_error_can_retry(self):
        self.fixture()
        failure = OSError(errno.EIO, "close failed")
        with self.fail_on_close(self.native / cache.FILES[1], failure):
            with self.assertRaises(OSError) as raised:
                cache.install(self.archive, self.native)
        self.assertIs(raised.exception, failure)
        self.assert_install_succeeds()

    def test_write_error_survives_close_error(self):
        self.fixture()
        failure = OSError(errno.ENOSPC, "disk full")
        with self.fail_on_close(self.native / cache.FILES[1], OSError("close failed")):
            with patch.object(cache.shutil, "copyfileobj", side_effect=[None, failure]):
                with self.assertRaises(OSError) as raised:
                    cache.install(self.archive, self.native)
        self.assertIs(raised.exception, failure)
        self.assert_install_succeeds()

    def test_file_created_after_preflight_survives(self):
        self.fixture()
        first, second = (self.native / name for name in cache.FILES[:2])
        copy = cache.shutil.copyfileobj

        def occupy_next(src, dst):
            copy(src, dst)
            second.write_bytes(b"external")

        with patch.object(cache.shutil, "copyfileobj", occupy_next):
            with self.assertRaises(FileExistsError):
                cache.install(self.archive, self.native)
        self.assertFalse(first.exists())
        self.assertEqual(second.read_bytes(), b"external")

    def test_replacements_survive_cleanup(self):
        self.fixture()
        first, second, third = (self.native / name for name in cache.FILES[:3])
        saved = self.root / "saved"
        copy = cache.shutil.copyfileobj

        def replace_and_fail(src, dst):
            if Path(dst.name) == third:
                first.unlink()
                first.write_bytes(b"external")
                second.rename(saved)
                second.symlink_to(saved)
                third.unlink()
                third.mkdir()
                raise OSError(errno.EIO, "write failed")
            copy(src, dst)

        with patch.object(cache.shutil, "copyfileobj", replace_and_fail):
            with self.assertRaisesRegex(OSError, "write failed"):
                cache.install(self.archive, self.native)
        self.assertEqual(first.read_bytes(), b"external")
        self.assertTrue(second.is_symlink())
        self.assertEqual(saved.read_text(), cache.FILES[1])
        self.assertTrue(third.is_dir())

    def test_cleanup_error_preserves_failure_and_continues(self):
        self.fixture()
        first, second = (self.native / name for name in cache.FILES[:2])
        failure = OSError(errno.ENOSPC, "disk full")
        unlink = Path.unlink

        def fail_unlink(path):
            if path == second:
                raise PermissionError("cannot remove")
            unlink(path)

        with patch.object(Path, "unlink", fail_unlink), patch.object(
                cache.shutil, "copyfileobj", side_effect=[None, failure]):
            with self.assertRaises(OSError) as raised:
                cache.install(self.archive, self.native)
        self.assertIs(raised.exception, failure)
        self.assertFalse(first.exists())
        self.assertTrue(second.exists())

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
