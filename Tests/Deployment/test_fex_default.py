# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the optimized, no-checkout build and its guards without Xcode or a device."""
import hashlib
import json
from pathlib import Path
import shlex
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
try:
    import translator as fex
finally:
    sys.path.pop(0)


class DefaultBuildTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix='profile-instr test ')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.plan = fex.DefaultBuild()

    def test_inputs_pinned_to_source_and_toolchain(self):
        self.assertNotIn(self.plan.profile, fex.options.fex_profiles()[1])
        self.assertEqual(set(self.plan.counts), set(fex.MODULES))
        self.assertEqual(len(self.plan.sources), 5)
        self.assertNotEqual(self.plan.counts['arm64ec'], self.plan.counts['wow64'])
        for key in ['SOURCE_SHA256', 'MINGW_SHA256']:
            with patch.object(fex.fetch_inputs, key, '0' * 64), self.assertRaises(ValueError):
                fex.DefaultBuild()
        origin = Path(fex.__file__).with_name('FEX')
        shutil.copytree(origin, self.root / 'FEX')
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ['build.json', 'build.cmake', 'arm64ec.txt', 'wow64.txt']:
                path = self.root / 'FEX' / name
                good = path.read_bytes()
                path.write_bytes(good + b' ')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.DefaultBuild()
                path.unlink()
                path.symlink_to(origin / name)
                with self.assertRaisesRegex(ValueError, 'regular file'):
                    fex.DefaultBuild()
                path.unlink()
                path.write_bytes(good)

    def test_profile_is_assembled_privately_and_checked_before_compilation(self):
        def merge(cmd, *, cwd, env, check):
            self.assertEqual(cmd, [self.root / 'llvm-profdata', 'merge', '-o',
                                   cwd / 'cold.profdata', cwd / 'counts.txt'])
            self.assertEqual((cwd / 'counts.txt').read_bytes(), self.plan.counts['arm64ec'])
            self.assertEqual((cwd / 'build.cmake').read_bytes(), self.plan.script)
            self.assertEqual((cwd / 'CMakeCache.txt').read_text(),
                             'CMAKE_PROJECT_FEX_INCLUDE:STRING=../out/build.cmake\n')
            self.assertTrue(check)
            (cwd / 'cold.profdata').write_bytes(b'unexpected output')

        with patch.object(fex.subprocess, 'run', side_effect=merge), self.assertRaisesRegex(ValueError, 'SHA-256'):
            self.plan.prepare(self.root / 'out', 'arm64ec', self.root, {})

    def commands(self, build, kind):
        flags = ['-march=armv8-a+crc']
        if kind == 'arm64ec':
            flags.append('-mcpu=cortex-a78')
        flags.append('-mtune=apple-m1')
        names = sorted(self.plan.sources)
        rows = []
        for i in range(60):
            args = ['clang++', *flags]
            if i < len(names):
                args.extend(['-fprofile-instr-use=' + str(build / 'cold.profdata'),
                             '-Werror=profile-instr-out-of-date', '-Werror=profile-instr-unprofiled'])
            path = build.parent / 'FEX/FEXCore/Source/Interface' / (names[i] if i < len(names) else f'{i}.cpp')
            rows.append({'command': shlex.join([*args, '-c', str(path)]), 'file': str(path),
                         'output': f'obj/FEXCore_object.dir/{i}.obj'})
        return rows

    def test_lifetime_trial_reuses_feedback_but_never_the_ordinary_module_pin(self):
        with patch.object(fex.LinkLifetimeKit, '_load'):
            trial = fex.LinkLifetimeKit(self.root)
        self.assertNotIn(trial.profile, fex.options.fex_profiles()[1])
        self.assertEqual(trial.recipe.counts, self.plan.counts)
        self.assertEqual(trial.recipe.sources, self.plan.sources)
        self.assertEqual(trial.recipe.targets, self.plan.targets)
        self.assertEqual(set(trial.modules), set(fex.MODULES))
        for kind in fex.MODULES:
            self.assertNotEqual(trial.modules[kind], self.plan.targets[kind]['module'])
            build = self.root / kind / 'out'
            build.mkdir(parents=True)
            rows = self.commands(build, kind)
            table = build / 'compile_commands.json'
            table.write_text(json.dumps(rows))
            data = b'trial ' + kind.encode()
            ordinary = b'ordinary ' + kind.encode()
            self.plan.targets[kind]['module'] = hashlib.sha256(ordinary).hexdigest()
            with patch.dict(trial.modules, {kind: hashlib.sha256(data).hexdigest()}):
                trial.check(build, kind, data)
                self.plan.check(build, kind, ordinary)
                with self.assertRaisesRegex(ValueError, 'block link lifetime'):
                    trial.check(build, kind, ordinary)
                with self.assertRaisesRegex(ValueError, 'optimized translator'):
                    self.plan.check(build, kind, data)
                table.write_text(json.dumps(rows[1:]))
                with self.assertRaises(ValueError):
                    trial.check(build, kind, data)

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS scratch aliases')
    def test_cmake_may_shorten_only_the_system_scratch_prefix(self):
        for short in (Path('/tmp'), Path('/var')):
            private = Path('/private') / short.name
            if short.resolve() != private:
                continue
            with self.subTest(root=short):
                kind = 'arm64ec'
                build = private / 'work' / kind / 'out'
                alias = short / build.relative_to(private)
                rows = self.commands(alias, kind)
                with patch.object(fex, 'check_apple_tune', return_value=rows):
                    self.plan.check_commands(build, kind)
                    rows[0]['command'] = self.commands(build, kind)[0]['command']
                    self.plan.check_commands(build, kind)
                    for field in ('file', 'command'):
                        original = rows[0][field]
                        for path in ('other', 'work/../work', 'work-copy'):
                            rows[0][field] = original.replace('/work/', '/' + path + '/')
                            with self.assertRaises(ValueError):
                                self.plan.check_commands(build, kind)
                        rows[0][field] = original

    def test_only_expected_sources_receive_feedback_and_only_exact_dll_is_accepted(self):
        for kind in fex.MODULES:
            build = self.root / kind / 'out'
            build.mkdir(parents=True)
            data = b'controlled module'
            self.plan.targets[kind]['module'] = hashlib.sha256(data).hexdigest()
            rows = self.commands(build, kind)
            table = build / 'compile_commands.json'
            table.write_text(json.dumps(rows))
            self.plan.check(build, kind, data)
            with self.assertRaisesRegex(ValueError, 'optimized translator'):
                self.plan.check(build, kind, data + b'x')
            sample = rows[0]
            altered = [
                rows[:-1],
                [dict(sample, file=rows[1]['file']), *rows[1:]],
                [dict(sample, file=rows[6]['file']), *rows[1:]],
                [dict(sample, command=rows[6]['command']), *rows[1:]],
                [dict(sample, command=sample['command'].replace('cold.profdata', 'other.profdata')), *rows[1:]],
                [dict(sample, command=sample['command'].replace('-Werror=profile-instr-out-of-date', '')), *rows[1:]],
                [*rows, dict(sample, command='clang++ -fprofile-instr-generate', output='helper.obj')],
            ]
            for i, candidate in enumerate(altered):
                with self.subTest(arch=kind, fault=i), self.assertRaises(ValueError):
                    table.write_text(json.dumps(candidate))
                    self.plan.check(build, kind, data)
