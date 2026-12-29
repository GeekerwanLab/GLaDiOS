# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check the downstream build contract without Xcode, the source archive or a device."""
import hashlib
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
try:
    import translator as fex
finally:
    sys.path.pop(0)

STUB = b'MZ' + bytes(62) + b'Wine builtin DLL\0'
REPORT = """Format: COFF-ARM64EC
    IMAGE_FILE_DLL (0x2000)
Import {
  Name: ntdll.dll
  Symbol: NtFlushInstructionCache (0)
}
Export {
  Ordinal: 1
  Name: BTCpu64FlushInstructionCache
}
CHPEMetadata [
]
"""


class TranslationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.app = self.root / 'app'
        self.targets = [self.app / name for group in fex.MODULES.values() for name in group]
        for dll in self.targets:
            dll.parent.mkdir(exist_ok=True, parents=True)
            dll.write_bytes(STUB)

    def kit(self, *, target='FEX/source', output=b'new\n'):
        folder = self.root / 'GLaDiOS/1023'
        folder.mkdir(exist_ok=True, parents=True)
        source = self.root / 'tree/FEX/source'
        source.parent.mkdir(exist_ok=True, parents=True)
        source.write_bytes(b'old\n')
        diff = folder / 'edit.patch'
        diff.write_text(f'--- a/{target}\n+++ b/{target}\n@@ -1 +1 @@\n-old\n+new\n')
        step = {'series': [diff.name], 'inputs': {'FEX/source': hashlib.sha256(source.read_bytes()).hexdigest()},
                'outputs': {'FEX/source': hashlib.sha256(output).hexdigest()}}
        manifest = folder / 'series.json'
        manifest.write_text(json.dumps({
            'format': 1, 'archive': fex.fetch_inputs.SOURCE_SHA256,
            'targets': {'arm64ec': step}, 'darwin': {},
            'sha256': {diff.name: hashlib.sha256(diff.read_bytes()).hexdigest()},
        }))
        return manifest, diff, source

    def test_research_uses_a_distinct_directory_and_pin_for_each_variant(self):
        manifest, _, _ = self.kit()
        self.assertEqual(set(fex.RESEARCH_SHA256),
                         {'scalar', 'scalar-rip', 'vector', 'wow64-absolute', 'scalar-mask', 'integer'})
        all_pins = {fex.STANDARD_SHA256, fex.SERIES_SHA256, fex.PREVIOUS_SERIES_SHA256,
                    *fex.RESEARCH_SHA256.values()}
        self.assertEqual(len(all_pins), 3 + len(fex.RESEARCH_SHA256))
        for variant in ('', '../standard', 'standard', 'other', 'scalar-mask-integer', 'Integer'):
            with self.assertRaises(ValueError):
                fex.SourceKit(self.root, research=variant)
        with self.assertRaises(ValueError):
            fex.SourceKit(self.root, standard=True, research='scalar')
        with self.assertRaisesRegex(ValueError, 'regular file'):
            fex.SourceKit(self.root, research='scalar')

        base = manifest.parent / 'research'
        locks = {}
        for i, variant in enumerate(fex.research_variants(), 1):
            folder = base / variant
            folder.mkdir(parents=True)
            shutil.copyfile(manifest.parent / 'edit.patch', folder / 'edit.patch')
            raw = manifest.read_bytes() + b'\n' * i
            (folder / 'series.json').write_bytes(raw)
            locks[variant] = hashlib.sha256(raw).hexdigest()
        with patch.object(fex, 'RESEARCH_SHA256', locks):
            for variant, expected in locks.items():
                kit = fex.SourceKit(self.root, research=variant)
                self.assertEqual((kit.profile, kit.series_sha256), ('research-' + variant, expected))
            shutil.copyfile(base / 'scalar' / 'series.json', base / 'scalar-rip' / 'series.json')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root, research='scalar-rip')
            shutil.copyfile(base / 'integer' / 'series.json', base / 'scalar-mask' / 'series.json')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root, research='scalar-mask')
            (base / 'scalar' / 'edit.patch').write_bytes(b'wrong source')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*edit.patch'):
                fex.SourceKit(self.root, research='scalar')

    def test_declarations_and_pe_controls_match_all_targets(self):
        keys, profiles = fex.options.fex_profiles()
        shared = {'SCALAR', 'SIMD', 'BITFIELDS'}
        ec = shared | {'LEA', 'BRANCH_MOVES', 'SETCC'}
        vector = {'MOVMSKPS', 'BLEND_MASK'}
        absolute = {'WOW64_ABSOLUTE_LOADS'}
        mask = {'SCALAR_MASK'}
        integer = {'NARROW_COMPARE', 'MOVZX_SHR', 'SHIFT_ALU', 'PRODUCT_ALU'}
        expected = {
            'standard': (ec, shared),
            'standard-apple-m1': (ec, shared),
            'experimental': (ec, shared),
            'research-scalar': (ec, shared),
            'research-scalar-rip': (ec | {'RIP_LOADS'}, shared),
            'research-vector': (ec | vector, shared | vector),
            'research-wow64-absolute': (ec, shared | absolute),
            'research-scalar-mask': (ec | mask, shared | mask),
            'research-integer': (ec | integer, shared | integer),
        }
        self.assertEqual(set(profiles), set(expected))
        self.assertEqual(keys, {'env.GLADIOS_FEX_' + n for n in ec | {'RIP_LOADS'} | vector | absolute | mask | integer})
        for profile, groups in expected.items():
            default, rows = profiles[profile]
            self.assertEqual(default, '1' if profile == 'experimental' else '0')
            for kind, names in zip(('arm64ec', 'wow64'), groups):
                with self.subTest(profile=profile, kind=kind):
                    modules = {'GLADIOS_FEX_' + key for key in names}
                    self.assertEqual({key for key, target in rows.items() if target in ('both', kind)}, modules)
                    if profile.startswith('research-') or profile == fex.APPLE_TUNE_PROFILE:
                        data = b''.join(name.encode() + b'\0' for name in sorted(modules))
                        fex.check_research_controls(profile, kind, data)
                        for wrong in (data.split(b'\0', 1)[1], data + b'GLADIOS_FEX_UNKNOWN\0'):
                            with self.assertRaisesRegex(ValueError, 'Unexpected FEX controls'):
                                fex.check_research_controls(profile, kind, wrong)
        with patch.object(fex, 'RESEARCH_SHA256', {'scalar': '0' * 64}):
            with self.assertRaisesRegex(ValueError, 'manifest pins differ'):
                fex.research_variants()

    def test_environment_covers_each_kit_and_foreign_pairs(self):
        path = Path(__file__).resolve().parents[1] / 'Runtime/Translation/check_environment.py'
        with patch.object(sys, 'path', list(sys.path)):
            probe = runpy.run_path(str(path))
        _, profiles = fex.options.fex_profiles()
        names = probe['NAMES']
        cases = set(probe['input_masks'](profiles))
        self.assertTrue(set(range(1024)) <= cases)
        self.assertLess(len(cases), 4096)
        for _, group in profiles.values():
            expected = {0}
            for name in group:
                expected |= {item | (1 << names.index(name)) for item in expected}
            self.assertTrue(expected <= cases)
        all_keys = (1 << len(names)) - 1
        for i in range(len(names)):
            for j in range(i + 1):
                pair = (1 << i) | (1 << j)
                self.assertTrue({pair, all_keys ^ pair} <= cases)

    def test_standard_and_experimental_kits_are_separate(self):
        # A single checkout may contain both kits. Selecting a different
        # profile must never fall through to whichever file is present.
        manifest, _, _ = self.kit()
        root = manifest.parent
        with self.assertRaisesRegex(ValueError, 'regular file'):
            fex.SourceKit(self.root, standard=True)
        standard = root / 'standard'
        standard.mkdir()
        shutil.copyfile(root / 'edit.patch', standard / 'edit.patch')
        raw = manifest.read_bytes() + b'\n'
        (standard / 'series.json').write_bytes(raw)
        std, exp = hashlib.sha256(raw).hexdigest(), hashlib.sha256(manifest.read_bytes()).hexdigest()
        self.assertEqual(len({fex.STANDARD_SHA256, fex.SERIES_SHA256, fex.PREVIOUS_SERIES_SHA256}), 3)
        with patch.object(fex, 'STANDARD_SHA256', std), patch.object(fex, 'SERIES_SHA256', exp):
            candidate = fex.SourceKit(self.root, standard=True)
            self.assertEqual((candidate.profile, candidate.series_sha256), ('standard', std))
            tuned = fex.SourceKit(self.root, standard=True, apple_tune=True)
            self.assertEqual((tuned.profile, tuned.series_sha256), ('standard-apple-m1', std))
            self.assertEqual(tuned.patches, candidate.patches)
            for params in ({}, {'research': 'scalar'}):
                with self.assertRaisesRegex(ValueError, 'standard FEX kit'):
                    fex.SourceKit(self.root, apple_tune=True, **params)
            trial = fex.SourceKit(self.root)
            self.assertEqual((trial.profile, trial.series_sha256), ('experimental', exp))
            (standard / 'series.json').write_bytes(manifest.read_bytes())
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root, standard=True, apple_tune=True)
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root, standard=True)
            manifest.write_bytes(raw)
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root)
            candidate.apply(self.root / 'tree', 'arm64ec')

    def test_standard_kit_is_checked_before_any_tool_runs(self):
        manifest, _, _ = self.kit()
        folder = manifest.parent / 'standard'
        folder.mkdir()
        digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
        shutil.copyfile(manifest, folder / 'series.json')
        target = folder / 'edit.patch'
        with patch.object(fex, 'STANDARD_SHA256', digest), patch.object(subprocess, 'run') as build:
            target.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*edit'):
                fex.SourceKit(self.root, standard=True)
            target.unlink()
            target.symlink_to(manifest.parent / 'edit.patch')
            with self.assertRaisesRegex(ValueError, 'regular file'):
                fex.SourceKit(self.root, standard=True)
            build.assert_not_called()

    def test_lifetime_trial_is_separate_from_instruction_kits(self):
        manifest, diff, source = self.kit()
        for kind in (fex.LinkLifetimeKit.profile, '../block-links-lifetime'):
            with self.assertRaisesRegex(ValueError, 'research variant'):
                fex.SourceKit(self.root, research=kind)
        with self.assertRaisesRegex(ValueError, 'regular file'):
            fex.LinkLifetimeKit(self.root)
        target = manifest.parent / 'research/block-links-lifetime'
        target.mkdir(parents=True)
        shutil.copyfile(manifest, target / manifest.name)
        patchfile = target / diff.name
        shutil.copyfile(diff, patchfile)
        with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
            fex.LinkLifetimeKit(self.root)
        digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
        with patch.object(fex.LinkLifetimeKit, 'manifest', digest):
            kit = fex.LinkLifetimeKit(self.root)
            self.assertEqual((kit.profile, kit.series_sha256), ('block-links-lifetime', digest))
            patchfile.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*edit.patch'):
                fex.LinkLifetimeKit(self.root)
            kit.apply(self.root / 'tree', 'arm64ec')
            self.assertEqual(source.read_bytes(), b'new\n')
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                kit.apply(self.root / 'tree', 'arm64ec')

    def test_previous_series_is_pinned_and_reported(self):
        manifest, diff, source = self.kit()
        digest = hashlib.sha256(manifest.read_bytes()).hexdigest()
        with patch.object(fex, 'PREVIOUS_SERIES_SHA256', digest):
            kit = fex.SourceKit(self.root)
            self.assertEqual(kit.profile, 'experimental')
            self.assertEqual(kit.series_sha256, digest)
            kit.apply(self.root / 'tree', 'arm64ec')
            self.assertEqual(source.read_bytes(), b'new\n')
            diff.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                fex.SourceKit(self.root)
            manifest.write_bytes(manifest.read_bytes() + b' ')
            with self.assertRaisesRegex(ValueError, 'SHA-256.*series.json'):
                fex.SourceKit(self.root)

    def test_verified_inputs_and_outputs(self):
        manifest, diff, source = self.kit()
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            fex.SourceKit(self.root)
        with patch.object(fex, 'SERIES_SHA256', hashlib.sha256(manifest.read_bytes()).hexdigest()):
            kit = fex.SourceKit(self.root)
            diff.write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                fex.SourceKit(self.root)
            kit.apply(self.root / 'tree', 'arm64ec')
            self.assertEqual(source.read_bytes(), b'new\n')
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                kit.apply(self.root / 'tree', 'arm64ec')

    def test_reject_unlisted_path_and_wrong_result(self):
        for target, reason in [('FEX/unlisted', 'Unexpected FEX'), ('FEX/source', 'SHA-256')]:
            with self.subTest(target=target):
                manifest, _, _ = self.kit(target=target, output=b'wrong')
                with patch.object(fex, 'SERIES_SHA256', hashlib.sha256(manifest.read_bytes()).hexdigest()):
                    with self.assertRaisesRegex(ValueError, reason):
                        fex.SourceKit(self.root).apply(self.root / 'tree', 'arm64ec')

    def test_static_library_inputs_not_shared(self):
        source = self.root / 'native/FEX'
        (source / 'build-ios').mkdir(parents=True)
        (source / 'build-ios/test.a').write_bytes(b'archive')
        (source / 'file.cpp').write_text('base')
        target = self.root / 'source'
        fex.source_tree(source.parent, None, target, 'arm64ec')
        self.assertFalse((target / 'FEX/build-ios').exists())
        (target / 'FEX/file.cpp').write_text('revision')
        self.assertEqual((source / 'file.cpp').read_text(), 'base')

    def test_reject_wrong_pe_or_missing_hybrid_metadata(self):
        with patch.object(subprocess, 'check_output', return_value=REPORT):
            self.assertIn('NtFlushInstructionCache (0)', fex.interface('tool', self.targets[0], 'arm64ec'))
            with self.assertRaises(ValueError):
                fex.interface('tool', self.targets[0], 'wow64')
        for field in ('IMAGE_FILE_DLL', 'CHPEMetadata [', 'Export {', 'Import {'):
            with patch.object(subprocess, 'check_output', return_value=REPORT.replace(field, '')):
                with self.assertRaises(ValueError):
                    fex.interface('tool', self.targets[0], 'arm64ec')
        self.targets[0].write_bytes(b'MZ')
        with self.assertRaisesRegex(ValueError, 'Wine builtin'):
            fex.interface('tool', self.targets[0], 'arm64ec')

    @staticmethod
    def commands(kind):
        cpu = ' -mcpu=cortex-a78' if kind == 'arm64ec' else ''
        return [{'output': f'CMakeFiles/FEXCore_object.dir/{i}.obj',
                 'command': f'clang++ -march=armv8-a+crc{cpu} -mtune=apple-m1 -c {i}.cpp'}
                for i in range(57)]

    def test_tuning_is_limited_to_the_expected_cores_and_target_flags(self):
        for kind in fex.MODULES:
            commands = self.commands(kind)
            altered = [commands[:-1], commands[:-1] + commands[:1],
                       commands + [{'output': 'helper.obj', 'command': 'clang -mtune=apple-m1'}]]
            good = commands[0]['command']
            cpu = ' -mcpu=cortex-a78'
            for wrong in (good.replace('apple-m1', 'apple-m4'), good.replace('-mtune=apple-m1', ''),
                          good.replace('armv8-a+crc', 'armv8.2-a'),
                          good.replace(cpu, '') if kind == 'arm64ec' else good + cpu):
                altered.append([dict(commands[0], command=wrong)] + commands[1:])
            for rows in altered:
                (self.root / 'compile_commands.json').write_text(json.dumps(rows))
                with self.assertRaises(ValueError):
                    fex.check_apple_tune(self.root, kind)

    def simulate_build(self, *, bad_export=False, missing_marker=None, tuned=False):
        def compile_dll(args, *, cwd, env, check):
            kind = args[-1]
            self.assertEqual(args, ['bash', new_base / 'fex-make.sh', kind])
            self.assertEqual(env['FEX_ARM64EC_BUILD'], str(cwd / 'out'))
            self.assertNotIn('FEX_MTUNE', env)
            self.assertNotIn('CMAKE_PROJECT_INCLUDE', env)
            self.assertNotIn('CMAKE_PROJECT_FEX_INCLUDE', env)
            cache = cwd / 'out/CMakeCache.txt'
            self.assertEqual(cache.exists(), tuned)
            out = cwd / 'out/Bin'
            out.mkdir(parents=True)
            marker = b'GLaDiOS: scalar fold=' if kind == 'arm64ec' else b'GLaDiOS: WoW64 bitfields='
            if kind == 'arm64ec' and missing_marker != kind:
                marker += b'GLaDiOS: branch moves='
            if kind == 'wow64' and missing_marker == kind:
                marker = b''
            if tuned:
                self.assertEqual(cache.read_text(), 'CMAKE_PROJECT_FEX_INCLUDE:STRING=../out/fex-apple.cmake\n')
                self.assertIn('FEXCore_object PRIVATE -mtune=apple-m1', (cwd / 'out/fex-apple.cmake').read_text())
                (cwd / 'out/compile_commands.json').write_text(json.dumps(self.commands(kind)))
                controls = ['SCALAR', 'BITFIELDS', 'SIMD']
                if kind == 'arm64ec':
                    controls.extend(['LEA', 'SETCC', 'BRANCH_MOVES'])
                marker += b''.join(b'GLADIOS_FEX_' + key.encode() + b'\0' for key in controls)
            (out / ('lib' + kind + 'fex.dll')).write_bytes(STUB + marker + kind.encode())

        def report(args, **kw):
            path = args[-1]
            if path.name in ('xtajit64.dll', 'xtajit64-avx.dll', 'libarm64ecfex.dll'):
                return REPORT
            text = REPORT.replace('COFF-ARM64EC', 'COFF-ARM64').replace('CHPEMetadata [', '')
            if bad_export and path.name == 'libwow64fex.dll':
                return text.replace('Ordinal: 1', 'Ordinal: 2')
            return text

        new_base = self.root / 'base'
        new_base.mkdir()
        digests = {p.name: hashlib.sha256(STUB).hexdigest() for p in self.targets}
        (new_base / 'provenance.json').write_text(json.dumps({'module_sha256': digests}))
        profile = 'standard-apple-m1' if tuned else 'standard'
        with patch.multiple(fex, BASE=new_base, host_tools=lambda *a: self.root, source_tree=lambda *a: a[2].mkdir()), \
                patch.object(subprocess, 'run', side_effect=compile_dll), \
                patch.object(subprocess, 'check_output', side_effect=report), \
                patch.dict(os.environ, FEX_MTUNE='native', CMAKE_PROJECT_INCLUDE='other', CMAKE_PROJECT_FEX_INCLUDE='other'):
            return fex.stage(self.root, self.app, None, Mock(spec=fex.SourceKit, profile=profile))

    def test_apple_tune_uses_original_script_and_private_outputs(self):
        result = self.simulate_build(tuned=True)
        self.assertEqual(len(result), 3)
        self.assertEqual(self.targets[0].read_bytes(), self.targets[1].read_bytes())

    def test_incomplete_wow_tuning_preserves_all_templates(self):
        rows = [self.commands('arm64ec'), self.commands('wow64')[:-1]]
        with patch.object(self, 'commands', side_effect=rows), self.assertRaisesRegex(ValueError, '57.*wow64'):
            self.simulate_build(tuned=True)
        self.assertTrue(all(path.read_bytes() == STUB for path in self.targets))

    def test_both_ec_names_and_wow_are_in_the_ipa_checklist(self):
        result = self.simulate_build()
        self.assertEqual(len(result), 3)
        self.assertEqual(self.targets[0].read_bytes(), self.targets[1].read_bytes())
        self.assertNotEqual(self.targets[0].read_bytes(), self.targets[2].read_bytes())
        for path in self.targets:
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), result[path.relative_to(self.app).as_posix()])

    def test_abi_mismatch_does_not_stage_either_target(self):
        with self.assertRaisesRegex(ValueError, 'imports or exports'):
            self.simulate_build(bad_export=True)
        self.assertTrue(all(path.read_bytes() == STUB for path in self.targets))

    def test_reject_missing_ec_branch_settings_before_staging(self):
        with self.assertRaisesRegex(ValueError, 'code generation settings'):
            self.simulate_build(missing_marker='arm64ec')
        self.assertTrue(all(path.read_bytes() == STUB for path in self.targets))

    def test_reject_missing_wow_marker_before_staging(self):
        with self.assertRaisesRegex(ValueError, 'code generation settings'):
            self.simulate_build(missing_marker='wow64')
        self.assertTrue(all(path.read_bytes() == STUB for path in self.targets))

    def test_require_expected_avx_template(self):
        self.targets[1].write_bytes(STUB + b'changed')
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            self.simulate_build()
        self.assertEqual(self.targets[0].read_bytes(), STUB)

    def test_manual_trials_review_the_pinned_standard_series(self):
        source = Path(__file__).resolve().parents[2] / 'Core/DeckTuneFEX.swift'
        self.assertIn(f'static let reviewedSeries = "{fex.STANDARD_SHA256}"', source.read_text())

    def test_research_defaults_are_bound_to_reviewed_inputs(self):
        source = Path(__file__).resolve().parents[2] / 'App/Integration/DeckFEXOptions.swift'
        for name in ('scalar', 'scalar-rip', 'vector', 'wow64-absolute', 'scalar-mask', 'integer'):
            self.assertIn(f'"research-{name}": ("{fex.RESEARCH_SHA256[name]}",', source.read_text())
