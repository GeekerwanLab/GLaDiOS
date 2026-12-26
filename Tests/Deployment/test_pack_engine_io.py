# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise link-cache reads and member comparisons with synthetic archives only."""
from contextlib import contextmanager
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
try:
    import pack_engine as engine
finally:
    sys.path.pop(0)


# arm64 Mach-O object with LC_BUILD_VERSION for iOS.
OBJECT = struct.pack("<14I", 0xfeedfacf, 0x0100000c, 0, 1, 1, 24, 0, 0,
                     0x32, 24, 2, 0, 0, 0)


def member(name, data):
    size = len(name) + len(data)
    header = f"#1/{len(name):<13}{'':32}{size:<10}`\n".encode()
    return header + name + data + b"\n" * (size % 2)


INDEX = b"!<arch>\n" + member(b"__.SYMDEF", b"index")


class PackEngineIOTests(unittest.TestCase):
    def test_read_requests_file_size_plus_one(self):
        data = INDEX + member(b"a.o", OBJECT)
        fdopen = engine.os.fdopen

        @contextmanager
        def observe(*args):
            with fdopen(*args) as stream, patch.object(stream, "read", wraps=stream.read) as read:
                yield stream
                read.assert_called_once_with(len(data) + 1)

        with tempfile.TemporaryDirectory() as tmp, patch.object(engine.os, "fdopen", observe):
            root = Path(tmp).resolve()
            (root / "lib.a").write_bytes(data)
            self.assertEqual(engine._read(root, root, "lib.a"), data)

    def test_read_rejects_growth_and_truncation_even_with_unchanged_metadata(self):
        data = INDEX + member(b"a.o", OBJECT)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve()
            path = root / "lib.a"
            path.write_bytes(data)
            before = path.stat()
            for changed in (data + b"x", data[:-1]):
                with self.subTest(size=len(changed)):
                    path.write_bytes(changed)
                    with patch.object(Path, "stat", return_value=before), \
                            patch.object(engine.os, "fstat", return_value=before), \
                            self.assertRaisesRegex(ValueError, "changed during read"):
                        engine._read(root, root, "lib.a")

    def test_object_offsets_exclude_names_and_padding(self):
        data = INDEX + member(b"a.o", OBJECT) + member(b"keep.o", OBJECT + b"\xff\0")
        members = engine._check_library(data)
        self.assertEqual([(name, data[start:end]) for name, start, end in members],
                         [(b"a.o", OBJECT), (b"keep.o", OBJECT + b"\xff\0")])

    def test_strip_compares_all_retained_objects_in_order(self):
        body = OBJECT + b"\xff\0"
        first = member(b"a.o", body)
        last = member(b"keep.o", body)
        data = INDEX + first + member(b"virtual.o", OBJECT) + last
        members = engine._check_library(data)

        def replace(args, **kwargs):
            args[3].write_bytes(result)

        with patch.object(engine.subprocess, "run", side_effect=replace):
            result = INDEX + first + last
            self.assertEqual(engine._strip_virtual(data, members), result)
            for change, objects in (
                ("renamed", first + member(b"swap.o", body)),
                ("reordered", last + first),
                ("missing", first),
                ("extra", first + last + first),
                ("shorter", first + member(b"keep.o", body[:-1])),
                ("longer", first + member(b"keep.o", body + b"x")),
                ("first object", member(b"a.o", OBJECT + b"x\0") + last),
                ("last byte", first + member(b"keep.o", body[:-1] + b"x")),
            ):
                with self.subTest(change=change), \
                        self.assertRaisesRegex(ValueError, "Unexpected changes outside virtual.o"):
                    result = INDEX + objects
                    engine._strip_virtual(data, members)
