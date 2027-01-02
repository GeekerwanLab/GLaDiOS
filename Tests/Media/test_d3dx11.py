# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""The 64-bit opt-in must not change the shipped Wine module."""
import json
import sys
import tempfile
import unittest
from hashlib import sha256
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
import media_audio
import wine_d3dx11 as wine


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
        self.module = wine.Module(self.src, sha256(self.src.read_bytes()).hexdigest(), 'a' * 40, 'wine-test')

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
            return media_audio.stage_d3dx11(self.out, self.module, self.app)

    def test_optional_sibling_only(self):
        self.assertEqual(self.stage(), {self.key: self.module.sha256,
                                        'arm64ec-windows/d3dx11_43.dll': sha256(b'stock').hexdigest()})
        self.assertEqual(self.dst.read_bytes(), self.src.read_bytes())
        self.assertEqual(self.stock.read_bytes(), b'stock')
        with self.assertRaises(ValueError):
            self.stage()

    def test_reject_invalid_pe_and_interface(self):
        for fault in ('machine', 'exports', 'imports', 'digest', 'stub'):
            if fault == 'digest':
                self.src.write_bytes(self.src.read_bytes() + b'tampered')
            if fault == 'stub':
                self.src.write_bytes(b'wrong')
            with self.subTest(fault=fault), self.assertRaises(ValueError):
                self.stage(fault)
            self.assertFalse(self.dst.exists())
            self.assertEqual(self.stock.read_bytes(), b'stock')


class WineReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.lock = self.root / 'deps.lock.json'
        self.commit = '1' * 40

    def fixture(self, *, commit=None, extra=False, wrong_sums=False):
        files = {name: {'before': 'a' * 40, 'after': 'b' * 40} for name in wine.FILES}
        if extra:
            files['another.c'] = next(iter(files.values()))
        delta = ''.join(f"diff --git a/{name} b/{name}\nindex {ids['before']}..{ids['after']} 100644\n"
                        for name, ids in files.items()).encode()
        index = {'schema_version': 1, 'repo': 'GeekerwanLab/wine', 'base': wine.BASE,
                 'commit': commit or self.commit, 'files': files}
        blobs = {wine.DELTA: delta, wine.INDEX: json.dumps(index).encode(), wine.DLL: b'module'}
        sums = ''.join(f'{sha256(data).hexdigest()}  {name}\n' for name, data in blobs.items())
        blobs[wine.SUMS] = (sums + (sums if wrong_sums else '')).encode()
        hashes = {key: sha256(data).hexdigest() for key, data in blobs.items()}
        dep = {'repo': 'GeekerwanLab/wine', 'commit': self.commit, 'branch': 'gladios/main',
               'release_assets': list(hashes), 'd3dx11': {'tag': 'wine-test', 'sha256': hashes}}
        self.lock.write_text(json.dumps({'dependencies': {'wine': dep}}))
        folder = self.root / 'wine' / hashes[wine.SUMS]
        folder.mkdir(parents=True, exist_ok=True)
        for name, data in blobs.items():
            (folder / name).write_bytes(data)
        return folder

    def test_offline_release_provenance(self):
        folder = self.fixture()
        module = wine.resolve(self.root, True, self.lock)
        self.assertEqual(module.path, folder / wine.DLL)
        self.assertEqual(module.provenance(), {'commit': self.commit, 'tag': 'wine-test',
                                               'sha256': sha256(b'module').hexdigest()})

    def test_reject_wrong_revision_paths_or_duplicate_sums(self):
        for changes in ({'commit': 'b' * 40}, {'extra': True}, {'wrong_sums': True}):
            self.fixture(**changes)
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                wine.resolve(self.root, True, self.lock)

    def test_reject_corrupt_or_missing_assets_offline(self):
        for name in wine.ASSETS:
            path = self.fixture() / name
            path.write_bytes(b'corrupt')
            with self.subTest(asset=name), self.assertRaises(ValueError):
                wine.resolve(self.root, True, self.lock)
            path.unlink()
            with self.subTest(missing=name), self.assertRaises(ValueError):
                wine.resolve(self.root, True, self.lock)
