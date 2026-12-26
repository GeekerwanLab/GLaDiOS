"""Synthetic, offline iOS link-cache publisher tests. Never open developer files."""
import errno
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
try:
    import pack_engine as engine
    import sync_inputs
finally:
    sys.path.pop(0)


def member(name, data):
    size = len(name) + len(data)
    header = ("#1/" + str(len(name))).ljust(16) + " " * 32 + str(size).ljust(10) + "`\n"
    return header.encode() + name + data + b"\n" * (size % 2)


def library(*names, platform=2):
    # BSD ar index and synthetic arm64 object headers with LC_BUILD_VERSION.
    data = struct.pack("<14I", 0xfeedfacf, 0x0100000c, 0, 1, 1, 24, 0, 0,
                       0x32, 24, platform, 0, 0, 0)
    return (b"!<arch>\n" + member(b"__.SYMDEF", b"index")
            + b"".join(member(name, data) for name in names))


class PublisherBundleTests(unittest.TestCase):
    def test_publisher_starts_from_only_its_installed_scripts(self):
        with tempfile.TemporaryDirectory() as folder:
            for name in sync_inputs.SCRIPTS:
                shutil.copyfile(sync_inputs.HERE / name, Path(folder) / name)
            result = subprocess.run(
                [sys.executable, "-IB", "sync_inputs.py", "--help"],
                cwd=folder, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)


class PackEngineTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve() / "project"
        self.dest = self.work.parent / "new.zip"
        self.native = self.work / "work/bcd/r18/native"
        self.native.mkdir(parents=True)
        self.fex = self.work / "work/bcd/r17/native/FEX"
        self.fex.mkdir(parents=True)
        (self.native / "FEX").symlink_to("../../r17/native/FEX")
        self.header = self.native / "FEX/build-ios/generated/git_version.h"
        self.lib = self.native / "app/Madeira/libntdll_unix.a"
        for path in engine.FILES:
            file = self.native / path
            file.parent.mkdir(parents=True, exist_ok=True)
            if path.endswith(".a"):
                file.write_bytes(library(b"virtual.o", b"keep.o"))
            else:
                file.write_bytes(b"#define INPUT \"" + os.fsencode(self.work) + b"/x\"\n")

    def pack(self, **options):
        engine.pack(self.native, self.dest, self.work, **options)

    def test_repeatable_and_only_listed_files(self):
        (self.native / "excluded.mobileprovision").write_bytes(b"excluded")
        before = self.header.read_bytes()
        self.pack()
        other = self.dest.with_name("other.zip")
        engine.pack(self.native, other, self.work)
        self.assertEqual(self.dest.read_bytes(), other.read_bytes())
        with zipfile.ZipFile(self.dest) as z:
            self.assertEqual(tuple(z.namelist()), tuple(engine.FILES))
            normalized = z.read(self.header.relative_to(self.native).as_posix())
            self.assertEqual(len(normalized), len(before))
            self.assertIn(b"/build/ideck/", normalized)
            self.assertNotIn(os.fsencode(self.work), normalized)
        self.assertEqual(self.header.read_bytes(), before)
        with self.assertRaises(FileExistsError):
            self.pack()
        self.assertEqual(self.dest.read_bytes(), other.read_bytes())

    def test_partial_write_allows_retry(self):
        def faulty_open(fd, mode):
            stream = open(fd, mode)
            if mode == "wb":
                write = stream.write

                def fail(data):
                    write(data[:7])
                    raise OSError(errno.ENOSPC, "disk full")

                stream.write = fail
            return stream

        with patch.object(engine.os, "fdopen", faulty_open):
            with self.assertRaises(OSError) as error:
                self.pack()
        self.assertEqual(error.exception.errno, errno.ENOSPC)
        self.assertEqual(list(self.dest.parent.iterdir()), [self.work])
        self.pack()
        self.assertEqual(self.dest.stat().st_mode & 0o777, 0o600)
        with zipfile.ZipFile(self.dest) as archive:
            self.assertIsNone(archive.testzip())

    def test_concurrent_target_survives(self):
        write_entry = engine.write_entry

        def compete(archive, name, data):
            write_entry(archive, name, data)
            if name == engine.FILES[-1]:
                with self.dest.open("xb") as winner:
                    winner.write(b"winner")

        with patch.object(engine, "write_entry", compete):
            with self.assertRaises(FileExistsError):
                self.pack()
        self.assertEqual(self.dest.read_bytes(), b"winner")
        self.assertCountEqual(self.dest.parent.iterdir(), [self.work, self.dest])

    def test_exclusive_copy_without_hard_links(self):
        def fail(src, dst, length):
            dst.write(src.read(7))
            raise OSError(errno.ENOSPC, "disk full")

        with patch.object(engine.os, "link", side_effect=OSError(errno.ENOTSUP, "no links")):
            with patch("shutil.copyfileobj", fail):
                with self.assertRaises(OSError) as error:
                    self.pack()
            self.assertEqual(error.exception.errno, errno.ENOSPC)
            self.assertEqual(list(self.dest.parent.iterdir()), [self.work])
            self.pack()
        other = self.dest.with_name("other.zip")
        engine.pack(self.native, other, self.work)
        self.assertEqual(self.dest.read_bytes(), other.read_bytes())
        self.assertEqual(self.dest.stat().st_mode & 0o777, 0o600)

    def test_failed_copy_preserves_replacement(self):
        def replace(src, dst, length):
            dst.write(src.read(7))
            self.dest.unlink()
            self.dest.write_bytes(b"winner")
            raise OSError(errno.ENOSPC, "disk full")

        with patch.object(engine.os, "link", side_effect=OSError(errno.ENOTSUP, "no links")):
            with patch("shutil.copyfileobj", replace):
                with self.assertRaises(OSError) as error:
                    self.pack()
        self.assertEqual(error.exception.errno, errno.ENOSPC)
        self.assertEqual(self.dest.read_bytes(), b"winner")
        self.assertCountEqual(self.dest.parent.iterdir(), [self.work, self.dest])

    def test_cleanup_error_preserves_copy_error(self):
        failure = OSError(errno.ENOSPC, "disk full")
        with patch.object(engine.os, "link", side_effect=OSError(errno.ENOTSUP, "no links")), \
                patch("shutil.copyfileobj", side_effect=failure), \
                patch.object(Path, "unlink", side_effect=OSError(errno.EIO, "cleanup failed")):
            with self.assertRaises(OSError) as raised:
                self.pack()
        self.assertIs(raised.exception, failure)

    def test_temp_cleanup_failure_does_not_invalidate_published_zip(self):
        with patch.object(engine.os, "unlink", side_effect=OSError(errno.EIO, "cleanup failed")), \
                self.assertLogs(engine.__name__, level="WARNING"):
            self.pack()
        with zipfile.ZipFile(self.dest) as archive:
            self.assertIsNone(archive.testzip())

    def test_strip_only_virtual(self):
        before = self.lib.read_bytes()

        def ar(args, check, env):
            self.assertEqual(args[:3], ["xcrun", "ar", "-d"])
            self.assertEqual(args[4:], ["virtual.o"])
            self.assertEqual(env["ZERO_AR_DATE"], "1")
            self.assertTrue(check)
            self.assertNotEqual(args[3], self.lib)
            self.assertEqual(args[3].read_bytes(), before)
            args[3].write_bytes(library(b"keep.o"))

        with patch.object(engine.subprocess, "run", side_effect=ar) as call:
            self.pack(strip_virtual=True)
        call.assert_called_once()
        self.assertEqual(self.lib.read_bytes(), before)
        with zipfile.ZipFile(self.dest) as z:
            self.assertEqual(z.read("app/Madeira/libntdll_unix.a"), library(b"keep.o"))

    def test_do_not_accept_unchanged_archive_after_ar(self):
        with patch.object(engine.subprocess, "run"):
            with self.assertRaisesRegex(ValueError, "virtual"):
                self.pack(strip_virtual=True)
        self.assertFalse(self.dest.exists())

    def test_wrong_library_type(self):
        for data in (b"text", b"!<arch>\n", library(b"other.o", platform=7)):
            self.lib.write_bytes(data)
            with self.assertRaises(ValueError):
                self.pack()
        self.assertFalse(self.dest.exists())

    def test_wrong_header_or_size(self):
        self.header.write_bytes(b"#define NAME\0\x10")
        with self.assertRaises(ValueError):
            self.pack()
        with self.header.open("wb") as f:
            f.truncate(2 * 1024 * 1024)
        with self.assertRaisesRegex(ValueError, "size"):
            self.pack()

    def test_unexpected_links(self):
        self.lib.unlink()
        self.lib.symlink_to(self.header)
        with self.assertRaisesRegex(ValueError, "link"):
            self.pack()
        self.lib.unlink()
        self.lib.write_bytes(library(b"member.o"))
        (self.native / "FEX").unlink()
        (self.native / "FEX").symlink_to(self.work.parent)
        with self.assertRaisesRegex(ValueError, "FEX link"):
            self.pack()
        self.assertFalse(self.dest.exists())

    def test_untrusted_paths(self):
        with self.assertRaises(ValueError):
            engine.pack(self.work.parent, self.dest, self.work)
        for name in ("./bad", "../escape", "/absolute", "x\\y", "a//b"):
            with self.assertRaises(ValueError):
                engine.write_entry(None, name, b"x")

    def test_sensitive_inputs(self):
        for text in ("/Us" "ers/example/x", "/private/var/x", "C:\\Users\\example\\x",
                     "-----BEGIN " "PRIVATE KEY-----", "test.mobileprovision",
                     "gh" "p_" + "x" * 36, "<key>RootPrivateKey</key>"):
            for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
                with self.assertRaisesRegex(ValueError, "sensitive"):
                    engine.sanitize(text.encode(encoding), self.work)
