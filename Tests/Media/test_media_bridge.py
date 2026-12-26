# SPDX-License-Identifier: GPL-3.0-only
"""Packaging must never preserve stale DXGI or replace unrelated runtime files."""
from hashlib import sha256
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]/'Tools/Build'))
from media_bridge import mark_builtin, stage_graphics, stage_media


class MediaPackaging(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.build = Path(tmp.name)/'media'
        self.app = Path(tmp.name)/'test.app'
        self.files = {}
        self.add_arch('arm64ec-windows')

    def add_arch(self, name, suffix=''):
        for base in self.build, self.app:
            (base/name).mkdir(parents=True, exist_ok=True)
        for stem in 'dxgi', 'd3d11':
            key = name + '/' + stem + suffix + '.dll'
            (self.app/key).write_bytes(b'old')
            data = key.encode('utf-8')
            (self.build/key).write_bytes(data)
            self.files[key] = sha256(data).hexdigest()
        (self.build/'verified.json').write_text(json.dumps(self.files))

    def test_only_verified_pair(self):
        untouched = self.app/'arm64ec-windows/winemetal.dll'
        untouched.write_bytes(b'unchanged')
        self.assertEqual(stage_media(self.build, self.app), self.files)
        self.assertEqual(untouched.read_bytes(), b'unchanged')
        for key in self.files:
            self.assertEqual((self.app/key).read_bytes(), key.encode('utf-8'))

    def test_two_architectures(self):
        self.add_arch('i386-windows')
        self.assertEqual(len(stage_media(self.build, self.app)), 4)

    def test_compatibility_pair_cannot_be_left_behind(self):
        old_manifest = (self.build/'verified.json').read_bytes()
        self.add_arch('arm64ec-windows', '-src')
        (self.build/'verified.json').write_bytes(old_manifest)
        with self.assertRaisesRegex(ValueError, 'module sets'):
            stage_media(self.build, self.app)
        for key in self.files:
            self.assertEqual((self.app/key).read_bytes(), b'old')

    def test_iv_graphics(self):
        self.add_arch('arm64ec-windows', '-src')
        self.add_arch('i386-windows')
        folder = self.build.parent
        (self.app/'BCDMetalFX').mkdir()
        (self.app/'BCDMetalFX/nvngx.dll').write_bytes(b'ngx')
        (folder/'nvngx.dll').write_bytes(b'ngx')
        for file in ('d3d12.dll', 'madeira_d3d12.dll'):
            (self.app/'arm64ec-windows'/file).write_bytes(b'iv')
        dll = folder/'madeira_d3d12.dll'
        dll.write_bytes(b'wrong converter')
        with self.assertRaisesRegex(ValueError, 'converter'):
            stage_graphics(folder, self.app)
        dll.write_bytes(b'madeira_d3d12 bc1 converter ea968d228a68b060\0')
        (folder/'nvngx.dll').write_bytes(b'other')
        with self.assertRaisesRegex(ValueError, 'NGX'):
            stage_graphics(folder, self.app)
        (folder/'nvngx.dll').write_bytes(b'ngx')
        manifest = stage_graphics(folder, self.app)
        self.assertEqual(len(manifest), 8)
        for file, expected in manifest.items():
            self.assertEqual(sha256((self.app/file).read_bytes()).hexdigest(), expected)
        for file in ('d3d12.dll', 'madeira_d3d12.dll'):
            self.assertEqual((self.app/'arm64ec-windows'/file).read_bytes(), dll.read_bytes())

    def test_builtin_stub_preserves_pe(self):
        dll = self.build/'i386.dll'
        for header in (b'', b'MZ', b'MZ' + bytes(58) + bytes([64, 0, 0, 0]) + b'PE\0\0'):
            dll.write_bytes(header)
            with self.assertRaises(ValueError):
                mark_builtin(dll)
            self.assertEqual(dll.read_bytes(), header)
        original = b'MZ' + bytes(58) + bytes([96, 0, 0, 0]) + bytes(32) + b'PE\0\0data'
        dll.write_bytes(original)
        mark_builtin(dll)
        self.assertEqual(dll.read_bytes(), original[:64] + b'Wine builtin DLL\0' + original[81:])

    def test_no_partial_replacement(self):
        (self.build/'arm64ec-windows/d3d11.dll').write_bytes(b'incomplete')
        with self.assertRaises(ValueError):
            stage_media(self.build, self.app)
        for key in self.files:
            self.assertEqual((self.app/key).read_bytes(), b'old')

    def test_missing_or_extra_module(self):
        for key in ['arm64ec-windows/winemetal.dll', 'i386-windows/d3d11.dll', '../other']:
            data = {**self.files, key: 'unverified'}
            (self.build/'verified.json').write_text(json.dumps(data))
            with self.assertRaises(ValueError):
                stage_media(self.build, self.app)
