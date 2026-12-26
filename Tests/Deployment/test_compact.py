# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise packaging with synthetic files only. Only codesign is simulated."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
import hashlib
import io
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
try:
    import compact
finally:
    sys.path.pop(0)


class StreamTests(unittest.TestCase):
    def test_slow_first_member_bounds_submission_and_preserves_order(self):
        submitted = []
        second = threading.Event()

        def items():
            for i in range(32):
                submitted.append(i)
                yield i

        def run(i):
            if i == 0:
                self.assertTrue(second.wait(5))
            if i == 1:
                second.set()
            return i

        with ThreadPoolExecutor(2) as pool:
            results = compact.ordered(pool, run, items(), 4)
            self.assertEqual(next(results), 0)
            self.assertEqual(submitted, list(range(4)))
            self.assertEqual(list(results), list(range(1, 32)))

    def test_compare_checks_both_ends_and_late_changes(self):
        class Reader(io.BytesIO):
            def read(self, size=-1):
                if not 0 < size <= compact.CHUNK:
                    raise AssertionError("unbounded read")
                return super().read(size)

        prefix = b"x" * compact.CHUNK
        for left, right in [(b"", b"x"), (b"x", b""), (b"ab", b"ac")]:
            with self.assertRaisesRegex(ValueError, "member"):
                compact.compare(Reader(prefix + left), Reader(prefix + right), "member")


@unittest.skipUnless(sys.platform == "darwin", "requires macOS zip and ditto")
class CompactTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.stage = self.root / "stage"
        self.app = self.stage / "Payload/Madeira.app"
        self.app.mkdir(parents=True)
        self.data = b"synthetic member" * 70000
        (self.app / "main").write_bytes(self.data)
        (self.app / "link").symlink_to("main")
        self.dest = self.root / "output.zip"
        self.src = self.root / "input.zip"
        self.signatures = []
        self.reject_extracted = False
        run = subprocess.run

        def platform(args, *, check, **kwargs):
            if args[0] != "codesign":
                return run(args, check=check, **kwargs)
            self.assertTrue(check)
            app = args[-1]
            self.assertTrue(app.is_relative_to(self.root))
            self.assertEqual(app.parts[-2:], ("Payload", "Madeira.app"))
            self.assertEqual((app / "main").read_bytes(), self.data)
            self.signatures.append(args[1:-1])
            if self.reject_extracted and app != self.app:
                raise subprocess.CalledProcessError(1, args)

        mock = patch.object(subprocess, "run", platform)
        mock.start()
        self.addCleanup(mock.stop)

    def build(self, library):
        expected = [["--verify", "--deep", "--strict"], ["--verify", "--strict", "--deep"]]
        with redirect_stdout(io.StringIO()):
            compact.from_build(self.stage, self.dest, library, workers=2)
        self.assertEqual(self.signatures, expected)
        with zipfile.ZipFile(self.dest) as result:
            self.assertEqual(result.read("Payload/Madeira.app/main"), self.data)
            self.assertEqual(result.read("Payload/Madeira.app/link"), b"main")
        with self.assertRaisesRegex(ValueError, "fresh destination"):
            compact.from_build(self.stage, self.dest, library)
        self.dest.unlink()
        self.signatures.clear()
        self.reject_extracted = True
        with self.assertRaises(subprocess.CalledProcessError):
            compact.from_build(self.stage, self.dest, library, workers=2)
        self.assertEqual(self.signatures, expected)
        self.assertEqual(list(self.root.iterdir()), [self.stage])

    def test_stored_and_tiny_members_do_not_queue_compression(self):
        with zipfile.ZipFile(self.src, "x") as source:
            source.writestr("Payload/Madeira.app/main", self.data, zipfile.ZIP_STORED)
            for index in range(40):
                source.writestr(f"Payload/Madeira.app/tiny-{index}", b"ok", zipfile.ZIP_DEFLATED)
        with patch.object(compact, "compression") as compressor, \
                patch.object(ThreadPoolExecutor, "submit", side_effect=AssertionError("unexpected worker")), \
                redirect_stdout(io.StringIO()):
            compact.pack(self.src, self.dest, compact.DEFAULT_LIB, 2)
        compressor.return_value.assert_not_called()
        self.assertEqual(self.signatures, [["--verify", "--strict", "--deep"]])
        self.assertEqual(self.src.read_bytes(), self.dest.read_bytes())

    def test_from_build_fallback(self):
        self.build(self.root / "missing.dylib")

    def test_interleaved_workers_and_inline_members_keep_independent_offsets(self):
        rng = random.Random(42)
        with zipfile.ZipFile(self.src, "x") as source:
            source.writestr("Payload/Madeira.app/main", self.data, zipfile.ZIP_DEFLATED)
            for i in range(24):
                size = (120, 90000, 8000)[i % 3]
                method = zipfile.ZIP_DEFLATED if i % 3 else zipfile.ZIP_STORED
                source.writestr(f"Payload/Madeira.app/input-{i}", rng.randbytes(size), method)
        # Return the original stream for every member, including large incompressible data.
        with patch.object(compact, "compression", return_value=lambda data, limit: None), \
                redirect_stdout(io.StringIO()):
            compact.pack(self.src, self.dest, compact.DEFAULT_LIB, 2)
        self.assertEqual(self.signatures, [["--verify", "--strict", "--deep"]])
        self.assertEqual(self.src.read_bytes(), self.dest.read_bytes())

    @unittest.skipUnless(compact.DEFAULT_LIB.is_file(), "requires libdeflate")
    def test_from_build_libdeflate(self):
        self.build(compact.DEFAULT_LIB)

    @unittest.skipUnless(compact.DEFAULT_LIB.is_file(), "requires libdeflate")
    def test_mixed_members_metadata_and_digest(self):
        main = zipfile.ZipInfo("Payload/Madeira.app/main", (2026, 1, 2, 3, 4, 6))
        main.external_attr = 0o100755 << 16
        main.extra = b"\xfe\xca\x02\x00xy"
        main.comment = b"member comment"
        with zipfile.ZipFile(self.src, "x") as z:
            z.writestr(main, self.data, zipfile.ZIP_DEFLATED, compresslevel=1)
            z.writestr("Payload/Madeira.app/stored", self.data)
            z.writestr("Payload/Madeira.app/unchanged", bytes(range(256)), zipfile.ZIP_DEFLATED)
            z.writestr("Payload/Madeira.app/tiny", b"tiny", zipfile.ZIP_DEFLATED)
            z.writestr("Payload/Madeira.app/empty", b"")
        with redirect_stdout(io.StringIO()) as log:
            compact.pack(self.src, self.dest, compact.DEFAULT_LIB, 2)
        self.assertEqual(self.signatures, [["--verify", "--strict", "--deep"]])
        self.assertIn(hashlib.sha256(self.dest.read_bytes()).hexdigest(), log.getvalue())
        self.assertLess(self.dest.stat().st_size, self.src.stat().st_size)
        with zipfile.ZipFile(self.src) as a, zipfile.ZipFile(self.dest) as b:
            self.assertEqual(a.namelist(), b.namelist())
            for x, y in zip(a.infolist(), b.infolist()):
                for key in ("external_attr", "extra", "date_time", "comment", "compress_type"):
                    self.assertEqual(getattr(x, key), getattr(y, key))
                self.assertEqual(a.read(x), b.read(y))
                if x.filename != main.filename:
                    self.assertEqual((x.compress_size, x.flag_bits), (y.compress_size, y.flag_bits))

    @unittest.skipUnless(compact.DEFAULT_LIB.is_file(), "requires libdeflate")
    def test_reject_unsupported_or_corrupt_packages_before_signature(self):
        for issue, error in [("comment", ValueError), ("flags", ValueError),
                             ("path", ValueError), ("crc", zipfile.BadZipFile)]:
            with self.subTest(issue=issue):
                name = "Payload/Madeira.app/" + {"path": "../bad", "flags": "文"}.get(issue, "main")
                with zipfile.ZipFile(self.src, "w") as z:
                    z.writestr(name, self.data)
                    if issue == "comment":
                        z.comment = b"unsupported"
                if issue == "crc":
                    with self.src.open("r+b") as f:
                        f.seek(30 + len(name) + compact.CHUNK)
                        f.write(b"!")
                with self.assertRaises(error):
                    compact.pack(self.src, self.dest, compact.DEFAULT_LIB, 2)
                self.assertEqual(self.signatures, [])
                self.assertCountEqual(self.root.iterdir(), [self.stage, self.src])


if __name__ == "__main__":
    unittest.main()
