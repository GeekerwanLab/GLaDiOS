# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""The 64-bit opt-in must not change the shipped Wine module."""
from hashlib import sha256
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
import media_audio


class D3DX11Packaging(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.out, self.app = root / 'out', root / 'app'
        self.key = 'arm64ec-windows/d3dx11_43-optin.dll'
        self.src, self.dst = self.out / self.key, self.app / self.key
        self.stock = self.dst.with_name('d3dx11_43.dll')
        self.src.parent.mkdir(parents=True)
        self.dst.parent.mkdir(parents=True)
        self.src.write_bytes(bytes(64) + b'Wine builtin DLL\0opt-in')
        self.stock.write_bytes(b'stock')

    def stage(self, fault=None):
        def exports(tool, path):
            names = {'D3DX11CreateShaderResourceViewFromFileW', 'D3DX11CreateShaderResourceViewFromMemory'}
            if path == self.src and fault == 'exports':
                names.add('unexpected')
            return names

        machine = 'I386' if fault == 'machine' else 'ARM64EC'
        with patch.object(media_audio, 'names', exports), \
                patch.object(media_audio, 'imports', lambda _, path: {path} if fault == 'imports' else set()), \
                patch.object(media_audio.subprocess, 'check_output', return_value=f'IMAGE_FILE_MACHINE_{machine} '):
            return media_audio.stage_d3dx11(self.out, self.out, self.app)

    def test_optional_sibling_only(self):
        self.assertEqual(self.stage(), {self.key: sha256(self.src.read_bytes()).hexdigest()})
        self.assertEqual(self.dst.read_bytes(), self.src.read_bytes())
        self.assertEqual(self.stock.read_bytes(), b'stock')
        with self.assertRaises(ValueError):
            self.stage()

    def test_reject_invalid_pe_and_interface(self):
        for fault in ('machine', 'exports', 'imports', 'stub'):
            if fault == 'stub':
                self.src.write_bytes(b'wrong')
            with self.subTest(fault=fault), self.assertRaises(ValueError):
                self.stage(fault)
            self.assertFalse(self.dst.exists())
            self.assertEqual(self.stock.read_bytes(), b'stock')
