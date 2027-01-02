# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Offline release, translator selection and archive regression tests."""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import ANY, patch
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

    def test_checked_in_release_pair(self):
        pair = runtime.locked()
        self.assertEqual(set(pair), {runtime.BCD, runtime.DXMT})
        self.assertIn('libdxmt_combined.a', pair[runtime.DXMT]['release_assets'])

    def test_wine_sources_and_host_checks_affect_the_restored_fingerprint(self):
        root = self.path.resolve()
        initial = runtime.fingerprint(root, runtime.BCD)
        paths = (
            'build/ntdll-unix/process_ios.c', 'build/ntdll-unix/virtual_ios.c',
            'build/ntdll-unix/signal_arm64_ios.c',
            'build/ntdll-unix/DeckHighVA.h', 'build/ntdll-unix/DeckHighVAWine.h',
            'build/ntdll-unix/DeckHighVAFault.h', 'tests/host/check-anon-store-flush.py',
            'tests/host/check-self-write.py', 'tests/host/check-high-va.py',
            'tests/host/check-pool-carve-merge.py', 'tests/host/check-pool-code-exit.py',
            'tests/host/check-pool-code-policy.py', 'tests/host/check-pool-startup-budget.py',
            'tests/host/check-rdr2-service-env.py', 'tests/host/check-sc-cef-gate.py',
            'tests/host/HOI4Mach.c', 'tests/host/HOI4Mock.h', 'tests/host/HOI4Owner.c',
            'tests/host/HOI4Random.c', 'tests/host/HOI4Scan.c', 'tests/host/HOI4Trial.c',
            'tests/host/check-hoi4-recent.py', 'tests/host/check-pool-placement.py',
            'tests/host/check-sc-helper-binary.py', 'tests/host/check-sc-ipc-split.py',
            'tests/host/check-sc-render-loop.py',
            'tests/host/HighVA.c', 'tests/host/HighVAFault.c', 'tests/host/HighVAWine.c',
        )
        for rel in paths:
            with self.subTest(path=rel):
                target = root / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(b'original')
                before = runtime.fingerprint(root, runtime.BCD)
                self.assertNotEqual(before, initial)
                target.write_bytes(b'changed')
                self.assertNotEqual(runtime.fingerprint(root, runtime.BCD), before)
                target.unlink()
                self.assertEqual(runtime.fingerprint(root, runtime.BCD), initial)

    def test_atomic_pair_and_reviewed_hashes(self):
        self.assertFalse(self.load())
        for name, dep in self.pins.items():
            dep['release_assets'].extend([runtime.DELTA, runtime.INDEX])
            dep['rdr2_runtime'] = {
                'tag': 'example.1', 'sha256': {runtime.SUMS: 'a' * 64, runtime.INDEX: 'b' * 64,
                                               runtime.DELTA: runtime.REVIEWED[name]},
            }
            with self.assertRaises(ValueError):
                self.load()  # Partial pair, or DXMT without the reuse delta.
        dep = self.pins[runtime.DXMT]
        dep['release_assets'].extend([runtime.REUSE_DELTA, runtime.REUSE_INDEX, runtime.PE_ARCHIVE])
        pin = dep['rdr2_runtime']
        pin['sha256'].update({runtime.REUSE_DELTA: runtime.REUSE_REVIEWED, runtime.REUSE_INDEX: 'c' * 64})
        self.assertEqual(self.load(), self.pins)
        for missing in (runtime.REUSE_DELTA, runtime.REUSE_INDEX, runtime.PE_ARCHIVE):
            assets = [p for p in dep['release_assets'] if p != missing]
            with self.subTest(missing=missing), patch.dict(dep, release_assets=assets), self.assertRaises(ValueError):
                self.load()
        for key, value in (('repo', 'elsewhere/repo'), ('commit', 'HEAD'), ('branch', 'another')):
            with patch.dict(dep, {key: value}), self.assertRaises(ValueError):
                self.load()
        with patch.dict(pin, tag='../unlocked'), self.assertRaises(ValueError):
            self.load()
        for delta in (runtime.DELTA, runtime.REUSE_DELTA):
            with patch.dict(pin['sha256'], {delta: '0' * 64}), self.assertRaises(ValueError):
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

    def test_dxmt_pins_both_deltas_but_only_caches_source_assets(self):
        commit = '1' * 40
        refs = {name: ('example.1', commit) for name in self.pins}
        releases = {name: {'example.bin': b'library'} for name in refs}
        dxmt = releases[runtime.DXMT]
        dxmt[runtime.PE_ARCHIVE] = b'modules'
        for name, delta, index, base, paths in (
            (runtime.BCD, runtime.DELTA, runtime.INDEX, runtime.BASE[runtime.BCD], runtime.FILES[runtime.BCD]),
            (runtime.DXMT, runtime.DELTA, runtime.INDEX, runtime.BASE[runtime.DXMT], runtime.FILES[runtime.DXMT]),
            (runtime.DXMT, runtime.REUSE_DELTA, runtime.REUSE_INDEX, runtime.REUSE_BASE, runtime.REUSE_FILES),
        ):
            files = {p: {'before': None, 'after': 'a' * 40} for p in sorted(paths)}
            data = releases[name]
            data[delta] = ''.join(f'diff --git a/{p} b/{p}\nnew file mode 100644\nindex '
                                  + '0' * 40 + '..' + 'a' * 40 + '\n' for p in files).encode()
            data[index] = json.dumps({'schema_version': 1, 'repo': self.pins[name]['repo'], 'commit': commit,
                                      'base': base, 'files': files}).encode()

        def prepare():
            for name, data in releases.items():
                directory = self.path / name
                directory.mkdir(exist_ok=True)
                for path, raw in data.items():
                    (directory / path).write_bytes(raw)
                sums = ''.join(f'{runtime.digest(raw)}  {path}\n' for path, raw in data.items())
                (directory / runtime.SUMS).write_text(sums)
            pin_rdr2.prepare(self.lock, self.path, refs)

        reviewed = {name: runtime.digest(data[runtime.DELTA]) for name, data in releases.items()}
        with patch.dict(runtime.REVIEWED, reviewed), \
                patch.object(runtime, 'REUSE_REVIEWED', runtime.digest(dxmt[runtime.REUSE_DELTA])):
            prepare()
            dep = self.pins[runtime.DXMT]
            hashes = dep['rdr2_runtime']['sha256']
            self.assertEqual(set(hashes), {runtime.SUMS, runtime.DELTA, runtime.INDEX,
                                           runtime.REUSE_DELTA, runtime.REUSE_INDEX})
            cache = self.path / 'rdr2' / runtime.DXMT / hashes[runtime.SUMS]
            cache.mkdir(parents=True)
            directory = self.path / runtime.DXMT
            for asset in hashes:
                (cache / asset).write_bytes((directory / asset).read_bytes())
            resolved = runtime.resolve(self.path, True, {runtime.DXMT: dep})[runtime.DXMT]
            incomplete = dict(resolved)
            del incomplete[runtime.REUSE_INDEX]
            with self.assertRaises(ValueError):
                runtime.verify_release(runtime.DXMT, dep, incomplete)
            for delta in (runtime.DELTA, runtime.REUSE_DELTA):
                self.assertEqual(resolved[delta], dxmt[delta])
                sums = resolved[runtime.SUMS].replace(hashes[delta].encode(), b'0' * 64)
                with patch.dict(hashes, {runtime.SUMS: runtime.digest(sums)}), self.assertRaises(ValueError):
                    runtime.verify_release(runtime.DXMT, dep, {**resolved, runtime.SUMS: sums})
            (cache / runtime.REUSE_INDEX).unlink()
            with self.assertRaises(ValueError):
                runtime.resolve(self.path, True, {runtime.DXMT: dep})
            (directory / runtime.PE_ARCHIVE).write_bytes(b'changed')
            with self.assertRaises(ValueError):
                pin_rdr2.prepare(self.lock, self.path, refs)
            # Even a rehashed manifest must describe the correct parent and paths.
            for index in (runtime.INDEX, runtime.REUSE_INDEX):
                original = json.loads(dxmt[index])
                for invalid in ({'base': '0' * 40}, {'commit': '9' * 40}, {'files': {}}):
                    raw = json.dumps({**original, **invalid}).encode()
                    with self.subTest(index=index, invalid=invalid), patch.dict(dxmt, {index: raw}), \
                            self.assertRaises(ValueError):
                        prepare()

    def test_dxmt_reuse_verifies_git_blobs_before_and_after_apply(self):
        root = self.path.resolve()
        rel = 'src/dxmt/dxmt_dynamic.cpp'
        target = root / rel
        target.parent.mkdir(parents=True)

        def blob(raw):
            return subprocess.check_output(['git', 'hash-object', '--stdin'], input=raw).decode().strip()

        before, after = blob(b'old\n'), blob(b'new\n')
        delta = (f'diff --git a/{rel} b/{rel}\nindex {before}..{after} 100644\n'
                 f'--- a/{rel}\n+++ b/{rel}\n@@ -1 +1 @@\n-old\n+new\n').encode()
        manifest = {'files': {rel: {'before': before, 'after': after}}}
        data = {runtime.REUSE_DELTA: delta, runtime.REUSE_INDEX: json.dumps(manifest).encode()}
        with patch.object(runtime, 'REUSE_FILES', {rel}), \
                patch.object(runtime, 'REUSE_REVIEWED', runtime.digest(delta)):
            other = root / 'outside.cpp'
            other.write_bytes(b'old\n')
            target.symlink_to(other)
            with self.assertRaises(ValueError):
                runtime.install_reuse(root, os.environ, data)
            target.unlink()
            target.write_bytes(b'stale\n')
            with self.assertRaises(ValueError):
                runtime.install_reuse(root, os.environ, data)
            target.write_bytes(b'old\n')
            runtime.install_reuse(root, os.environ, data)
            self.assertEqual(target.read_bytes(), b'new\n')
            with self.assertRaises(ValueError):
                runtime.install_reuse(root, os.environ, data)
            target.write_bytes(b'old\n')
            manifest['files'][rel]['after'] = 'a' * 40
            data[runtime.REUSE_INDEX] = json.dumps(manifest).encode()
            with self.assertRaises(ValueError):
                runtime.install_reuse(root, os.environ, data)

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

    def asset_fixture(self):
        dep = self.pins[runtime.BCD]
        sha = runtime.digest(b'good')
        dep['rdr2_runtime'] = {'tag': 'release.1', 'sha256': {runtime.SUMS: sha}}
        asset = {'id': 17, 'state': 'uploaded', 'name': runtime.SUMS, 'size': 4, 'digest': 'sha256:' + sha}
        release = {'tag_name': 'release.1', 'draft': False, 'assets': [asset]}
        return dep, sha, asset, release

    def test_public_api_retry_only_after_transport_failure(self):
        dep, sha, _, release = self.asset_fixture()
        api = 'https://api.github.com/repos/GeekerwanLab/bcd-games/releases/'
        path = self.path / runtime.SUMS
        releases = {}

        def retry():
            return runtime.public_asset(dep, runtime.SUMS, releases)

        def curl(args, **opts):
            if args[-1] == 'primary':
                return subprocess.CompletedProcess(args, 28)
            self.assertEqual(opts['env'], {})
            self.assertIn('-q', args)
            self.assertFalse(any('authorization' in flag.lower() for flag in args))
            if args[-1] == api + 'tags/release.1':
                return subprocess.CompletedProcess(args, 0, json.dumps(release).encode())
            self.assertEqual(args[-1], api + 'assets/17')
            self.assertIn('Range: bytes=0-3', args)
            self.assertIn('Accept: application/octet-stream', args)
            return subprocess.CompletedProcess(args, 0, b'good')

        with patch.object(runtime.fetch_inputs.time, 'sleep'), patch.object(subprocess, 'run', side_effect=curl) as run:
            with self.assertRaises(ValueError):
                runtime.cached(path, sha, 'primary', True, retry=retry)
            run.assert_not_called()
            self.assertEqual(runtime.cached(path, sha, 'primary', False, retry=retry), b'good')
            self.assertEqual(run.call_count, 3)
            self.assertEqual(runtime.cached(path, sha, 'primary', True, retry=retry), b'good')
            path.write_bytes(b'evil')
            with self.assertRaises(ValueError):
                runtime.cached(path, sha, 'primary', False, retry=retry)
            self.assertEqual(run.call_count, 3)
            self.assertEqual(path.read_bytes(), b'evil')

    def test_no_retry_on_wrong_primary_bytes(self):
        def curl(args, **opts):
            Path(args[args.index('--output') + 1]).write_bytes(b'evil')
            return subprocess.CompletedProcess(args, 0)
        path = self.path / runtime.SUMS
        with patch.object(subprocess, 'run', side_effect=curl), self.assertRaisesRegex(ValueError, 'SHA-256'):
            runtime.cached(path, runtime.digest(b'good'), 'primary', False, retry=lambda: self.fail('retried'))
        self.assertFalse(path.exists())

    def test_reject_wrong_api_release_filename_size_or_hash(self):
        dep, _, asset, release = self.asset_fixture()
        invalid = [dict(release, tag_name='other'), dict(release, draft=True),
                   dict(release, assets=[asset, asset]), {}, []]
        for change in ({'id': True}, {'name': 'other'}, {'size': 0}, {'size': 524289},
                       {'state': 'new'}, {'digest': 'sha256:' + 'a' * 64}):
            invalid.append(dict(release, assets=[dict(asset, **change)]))
        for raw in [b'<html>', *(json.dumps(item).encode() for item in invalid)]:
            with self.subTest(raw=raw), patch.object(runtime.engine_download, '_request', return_value=raw) as read:
                with self.assertRaises(ValueError):
                    runtime.public_asset(dep, runtime.SUMS, {})
                read.assert_called_once()
        for raw in [b'goo', b'evil']:
            with patch.object(runtime.engine_download, '_request', side_effect=[json.dumps(release), raw]):
                with self.assertRaises(ValueError):
                    runtime.public_asset(dep, runtime.SUMS, {})

    def test_no_partial_restore_or_symlinks(self):
        with self.assertRaises(ValueError):
            runtime.install(self.path, os.environ, {runtime.BCD: b''})
        leaf = self.path / 'src'
        leaf.symlink_to(self.path)
        with self.assertRaises(ValueError):
            runtime.fingerprint(self.path, runtime.DXMT)

    def test_default_is_paired_explicit_selections_are_preserved(self):
        for flags, paired in (([], True), (['--no-fex-lto'], True), (['--fex-lto'], False),
                              (['--fex-wide-lto'], False),
                              (['--fex-core-feedback'], False),
                              (['--template-fex'], False), (['--source-fex', 'sample'], False),
                              (['--standard-fex', 'sample'], False), (['--fex-link-lifetime', 'sample'], False)):
            with self.subTest(flags=flags), contextlib.ExitStack() as stack:
                stack.enter_context(patch.object(sys, 'argv', ['device.py', '--offline', '--out',
                                                              str(self.path / (flags[0] if flags else 'new')), *flags]))
                for method in ('configure', 'run', 'resolve_font'):
                    stack.enter_context(patch.object(device, method))
                stack.enter_context(patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)))
                stack.enter_context(patch.object(device.kosmickrisp, 'resolve'))
                wine = stack.enter_context(patch.object(device.wine_d3dx11, 'resolve'))
                stack.enter_context(patch.object(runtime, 'locked', return_value=self.pins))
                get = stack.enter_context(patch.object(runtime, 'resolve'))
                kit = stack.enter_context(patch.object(fex, 'resolve'))
                if flags and flags[0] in ('--source-fex', '--standard-fex', '--fex-link-lifetime', '--research-fex'):
                    stack.enter_context(patch.object(device.translator, 'SourceKit'))
                    stack.enter_context(patch.object(device.translator, 'LinkLifetimeKit'))
                host = stack.enter_context(patch.object(device, 'compile_host'))
                assembly = stack.enter_context(patch.object(device, 'assemble'))
                device.main()
                get.assert_called_once_with(device.CACHE, True, self.pins)
                wine.assert_called_once_with(device.CACHE, True)
                self.assertTrue(host.call_args.kwargs['rdr2'])
                self.assertEqual(assembly.call_args.kwargs['runtime'], self.pins)
                self.assertEqual(kit.called, paired)
                self.assertIs(assembly.call_args.kwargs['secondary'], kit.return_value if paired else None)

    def test_reject_stale_host_or_either_graphics_alias(self):
        host = (b'[fex-host] mode=%c added=%u steam=%s appmanifest_3240220.acf '
                b'GTA V Enhanced CEF uses the code budget 608 MiB upper run [pool-recycle] image reclaim expanded '
                b'MADEIRA_HOI4_RECENT [hoi4-va] size= '
                b'comparison superseded by game start [rdr2-fex] selected Steam translator '
                b'adaptive-gpu-pressure rdr2-visible-frames MADEIRA_POOL_SPLIT_BUDGET')
        pe = b'd3d12-air-index d3d12-texture-heap-mb spikes v2: us'
        files = {'Madeira': host, 'arm64ec-windows/d3d12.dll': pe, 'arm64ec-windows/madeira_d3d12.dll': pe}
        cases = [({}, None)]
        cases.extend(({name: data[1:]}, name) for name, data in files.items())
        for missing in (b' steam=%s', b'appmanifest_3240220.acf',
                        b'GTA V Enhanced CEF uses the code budget', b'608 MiB upper run',
                        b'MADEIRA_HOI4_RECENT', b'[hoi4-va] size='):
            cases.append(({'Madeira': host.replace(missing, b'')}, missing))
        for replacements, stale in cases:
            with self.subTest(stale=stale):
                stream = io.BytesIO()
                with zipfile.ZipFile(stream, 'w') as out:
                    for name, data in files.items():
                        out.writestr('Payload/Madeira.app/' + name, replacements.get(name, data))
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

    def test_paired_package_verifier_requires_the_requested_primary_build(self):
        path = self.path / 'test.ipa'
        (self.path / runtime.SUMS).write_text('b' * 64 + '  test.ipa\n')
        normal = device.translator.DefaultBuild()
        base = device.translator.ProfiledBuild()
        with patch.object(runtime, 'locked', return_value=self.pins), patch.object(runtime, 'resolve'), \
                patch.object(runtime, 'provenance', return_value={'runtime': 'test'}), \
                patch.object(fex, 'resolve') as secondary, patch.object(runtime, 'check_package'), \
                patch.object(fex, 'check_package') as check_pair, \
                patch.object(verify_rdr2.universal, 'inspect_universal') as inspect:
            kit = secondary.return_value
            for build, rollback in ((normal, False), (base, True)):
                info = {'IDeckBuild': 'test', 'GLaDiOSRDR2Runtime': {'runtime': 'test'},
                        'GLaDiOSRDR2FEXProfile': kit.profile, 'GLaDiOSRDR2FEXSeries': kit.series_sha256,
                        'GLaDiOSFEXProfile': build.profile, 'GLaDiOSFEXSeries': build.series_sha256}
                inspect.return_value = info, None, None
                with self.assertRaisesRegex(ValueError, 'GLaDiOSFEX'):
                    verify_rdr2.verify(path, self.path, True, no_fex_lto=not rollback)
                for other in (normal, base):
                    check_pair.reset_mock()
                    with zipfile.ZipFile(path, 'w') as archive:
                        for kind, names in device.translator.MODULES.items():
                            for name in names:
                                archive.writestr('Payload/Madeira.app/' + name, other.targets[kind]['module'])
                    with patch.object(runtime, 'digest', side_effect=lambda data: data.decode()):
                        if build is other:
                            verify_rdr2.verify(path, self.path, True, no_fex_lto=rollback)
                        else:
                            with self.assertRaisesRegex(ValueError, 'xtajit.dll'):
                                verify_rdr2.verify(path, self.path, True, no_fex_lto=rollback)
                    check_pair.assert_called_once_with(ANY, True)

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
