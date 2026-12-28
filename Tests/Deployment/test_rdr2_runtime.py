# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Offline release, translator selection and archive regression tests."""
import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools/Build'))
import device
import pin_rdr2
import rdr2_fex as fex
import rdr2_runtime as runtime
import verify_rdr2


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        self.lock = json.loads((ROOT / 'deps.lock.json').read_bytes())
        self.pins = {}
        for name in runtime.BASE:
            dep = self.lock['dependencies'][name]
            dep.pop('rdr2_runtime', None)
            dep['release_assets'] = [runtime.SUMS, 'example.bin']
            self.pins[name] = dep
        self.file = self.path / 'test.json'

    def load(self):
        self.file.write_text(json.dumps(self.lock))
        return runtime.locked(self.file)

    def test_atomic_pair_and_reviewed_hashes(self):
        self.assertFalse(self.load())
        for name, dep in self.pins.items():
            dep['release_assets'].extend([runtime.DELTA, runtime.INDEX])
            dep['rdr2_runtime'] = {
                'tag': 'example.1', 'sha256': {runtime.SUMS: 'a' * 64, runtime.INDEX: 'b' * 64,
                                               runtime.DELTA: runtime.REVIEWED[name]},
            }
            if name == runtime.BCD:
                with self.assertRaises(ValueError):
                    self.load()
        self.assertEqual(self.load(), self.pins)
        for key, value in (('repo', 'elsewhere/repo'), ('commit', 'HEAD'), ('branch', 'another')):
            with patch.dict(dep, {key: value}), self.assertRaises(ValueError):
                self.load()
        pin = dep['rdr2_runtime']
        with patch.dict(pin, tag='../unlocked'), self.assertRaises(ValueError):
            self.load()
        with patch.dict(pin['sha256'], {runtime.DELTA: '0' * 64}), self.assertRaises(ValueError):
            self.load()
        del dep['rdr2_runtime']
        with self.assertRaises(ValueError):
            self.load()

    def test_release_manifests_blobs_paths_and_prebuilts(self):
        name = runtime.BCD
        directory = self.path / name
        directory.mkdir()
        dep = self.pins[name]
        commit = '1' * 40
        refs = {name: ('example.1', commit)}
        data = {
            'example.bin': b'sample',
            runtime.DELTA: b'diff --git a/src/test.c b/src/test.c\nnew file mode 100644\nindex '
                           + b'0' * 40 + b'..' + b'a' * 40 + b'\n',
        }
        expected = {
            'schema_version': 1, 'repo': dep['repo'], 'base': runtime.BASE[name], 'commit': commit,
            'files': {'src/test.c': {'before': None, 'after': 'a' * 40}},
        }

        def prepare(extra=b'', **fields):
            data[runtime.INDEX] = json.dumps({**expected, **fields}).encode()
            for path, raw in data.items():
                (directory / path).write_bytes(raw)
            sums = ''.join(runtime.digest(raw) + '  ' + path + '\n' for path, raw in data.items())
            (directory / runtime.SUMS).write_bytes(sums.encode() + extra)
            pin_rdr2.prepare(self.lock, self.path, refs)

        with patch.dict(runtime.FILES, {name: {'src/test.c'}}), \
                patch.dict(runtime.REVIEWED, {name: runtime.digest(data[runtime.DELTA])}):
            prepare()
            with self.assertRaises(ValueError):
                prepare(b'0' * 64 + b'  example.bin\n')
            for invalid in ({'base': '0' * 40}, {'repo': 'bad'}, {'commit': '9' * 40},
                            {'files': {'src/other.c': {'before': None, 'after': 'a' * 40}}},
                            {'files': {'src/test.c': {'before': '0' * 40, 'after': 'a' * 40}}},
                            {'files': {'src/test.c': {'before': None, 'after': 'c' * 40}}}):
                with self.subTest(case=invalid), self.assertRaises(ValueError):
                    prepare(**invalid)
            prepare()
            (directory / 'example.bin').write_bytes(b'changed')
            with self.assertRaises(ValueError):
                pin_rdr2.prepare(self.lock, self.path, refs)
            data[runtime.DELTA] += b'changed'
            with self.assertRaises(ValueError):
                prepare()

    def test_no_download_offline_no_replacement_of_changed_bytes(self):
        path = self.path / 'test'
        sha = runtime.digest(b'good')
        with patch.object(runtime.fetch_inputs, '_fetch') as download:
            with self.assertRaises(ValueError):
                runtime.cached(path, sha, 'unused', True)
            path.write_bytes(b'bad')
            with self.assertRaises(ValueError):
                runtime.cached(path, sha, 'unused', False)
            self.assertEqual(path.read_bytes(), b'bad')
            path.write_bytes(b'good')
            self.assertEqual(runtime.cached(path, sha, 'unused', True), b'good')
            alias = self.path / 'alias'
            alias.symlink_to(path)
            with self.assertRaises(ValueError):
                runtime.cached(alias, sha, 'unused', True)
            download.assert_not_called()

    def test_no_partial_restore_or_symlinks(self):
        with self.assertRaises(ValueError):
            runtime.install(self.path, os.environ, {runtime.BCD: b''})
        leaf = self.path / 'src'
        leaf.symlink_to(self.path)
        with self.assertRaises(ValueError):
            runtime.fingerprint(self.path, runtime.DXMT)

    def test_default_is_paired_explicit_selections_are_preserved(self):
        for flags, paired in (([], True), (['--template-fex'], False), (['--source-fex', 'sample'], False),
                              (['--standard-fex', 'sample'], False), (['--fex-link-lifetime', 'sample'], False)):
            with self.subTest(flags=flags), contextlib.ExitStack() as stack:
                stack.enter_context(patch.object(sys, 'argv', ['device.py', '--offline', '--out',
                                                              str(self.path / (flags[0] if flags else 'new')), *flags]))
                for method in ('configure', 'run', 'resolve_font'):
                    stack.enter_context(patch.object(device, method))
                stack.enter_context(patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)))
                stack.enter_context(patch.object(device.kosmickrisp, 'resolve'))
                stack.enter_context(patch.object(runtime, 'locked', return_value=self.pins))
                get = stack.enter_context(patch.object(runtime, 'resolve'))
                kit = stack.enter_context(patch.object(fex, 'resolve'))
                if flags:
                    stack.enter_context(patch.object(device.translator, 'SourceKit'))
                    stack.enter_context(patch.object(device.translator, 'LinkLifetimeKit'))
                host = stack.enter_context(patch.object(device, 'compile_host'))
                assembly = stack.enter_context(patch.object(device, 'assemble'))
                device.main()
                get.assert_called_once_with(device.CACHE, True, self.pins)
                self.assertTrue(host.call_args.kwargs['rdr2'])
                self.assertEqual(assembly.call_args.kwargs['runtime'], self.pins)
                self.assertEqual(kit.called, paired)
                self.assertIs(assembly.call_args.kwargs['secondary'], kit.return_value if paired else None)

    def test_reject_stale_host_or_either_graphics_alias(self):
        host = (b'[fex-host] mode=%c added=%u [pool-recycle] image reclaim expanded '
                b'comparison superseded by game start [rdr2-fex] selected Steam translator '
                b'adaptive-gpu-pressure rdr2-visible-frames MADEIRA_POOL_SPLIT_BUDGET')
        pe = b'd3d12-air-index d3d12-texture-heap-mb spikes v2: us'
        files = {'Madeira': host, 'arm64ec-windows/d3d12.dll': pe, 'arm64ec-windows/madeira_d3d12.dll': pe}
        for stale in [None, *files]:
            with self.subTest(stale=stale):
                stream = io.BytesIO()
                with zipfile.ZipFile(stream, 'w') as out:
                    for name, data in files.items():
                        out.writestr('Payload/Madeira.app/' + name, data if name != stale else data[1:])
                with zipfile.ZipFile(stream) as ipa:
                    if stale:
                        with self.assertRaises(ValueError):
                            runtime.check_package(ipa)
                    else:
                        runtime.check_package(ipa)

    def test_reject_package_built_with_another_release_or_ambiguous_checksum(self):
        for name, dep in self.pins.items():
            dep['rdr2_runtime'] = {'tag': 'v1', 'sha256': {runtime.SUMS: 'a' * 64}}
        archive = self.path / 'test.ipa'
        line = 'b' * 64 + '  test.ipa\n'
        sums = self.path / runtime.SUMS
        with patch.object(runtime, 'locked', return_value=self.pins), patch.object(runtime, 'resolve'), \
                patch.object(fex, 'resolve'), patch.object(verify_rdr2.universal, 'inspect_universal') as inspect:
            for text in ('', line + line, line.replace('test.ipa', 'other.ipa')):
                sums.write_text(text)
                with self.assertRaises(ValueError):
                    verify_rdr2.verify(archive, self.path, True)
            inspect.assert_not_called()
            sums.write_text(line)
            for name in self.pins:
                for key in ('commit', 'sums', 'tag'):
                    stamp = runtime.provenance(self.pins)
                    stamp[name][key] = 'other'
                    inspect.return_value = ({'GLaDiOSRDR2Runtime': stamp}, None, None)
                    with self.subTest(repo=name, key=key), self.assertRaisesRegex(ValueError, 'runtime'):
                        verify_rdr2.verify(archive, self.path, True)

    def test_missing_changed_or_extra_translator(self):
        prefix = 'Payload/Madeira.app/RDR2FEX/'
        modules = {'a/w.dll': b'first', 'b/x.dll': b'second'}
        with patch.object(fex, 'MODULES', {k: runtime.digest(v) for k, v in modules.items()}):
            for files, ok in [(modules, True), ({}, False), ({'a/w.dll': b'first'}, False),
                              ({**modules, 'b/x.dll': b'changed'}, False), ({**modules, 'other': b'other'}, False)]:
                stream = io.BytesIO()
                with zipfile.ZipFile(stream, 'w') as z:
                    for k, v in files.items():
                        z.writestr(prefix + k, v)
                with zipfile.ZipFile(stream) as z:
                    if ok:
                        fex.check_package(z, True)
                    else:
                        with self.assertRaises(ValueError):
                            fex.check_package(z, True)
                    if not files:
                        fex.check_package(z, False)
                    else:
                        with self.assertRaises(ValueError):
                            fex.check_package(z, False)
