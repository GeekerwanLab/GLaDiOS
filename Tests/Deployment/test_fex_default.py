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
        self.plan = fex.ProfiledBuild()

    def test_inputs_pinned_to_source_and_toolchain(self):
        self.assertNotIn(self.plan.profile, fex.options.fex_profiles()[1])
        self.assertEqual(set(self.plan.counts), set(fex.MODULES))
        self.assertEqual(len(self.plan.sources), 5)
        self.assertNotEqual(self.plan.counts['arm64ec'], self.plan.counts['wow64'])
        for key in ['SOURCE_SHA256', 'MINGW_SHA256']:
            with patch.object(fex.fetch_inputs, key, '0' * 64), self.assertRaises(ValueError):
                fex.ProfiledBuild()
        origin = Path(fex.__file__).with_name('FEX')
        shutil.copytree(origin, self.root / 'FEX')
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ['build.json', 'build.cmake', 'arm64ec.txt', 'wow64.txt']:
                path = self.root / 'FEX' / name
                good = path.read_bytes()
                path.write_bytes(good + b' ')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.ProfiledBuild()
                path.unlink()
                path.symlink_to(origin / name)
                with self.assertRaisesRegex(ValueError, 'regular file'):
                    fex.ProfiledBuild()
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

    def test_core_feedback_inherits_the_default_wow64_recipe(self):
        plan, base = fex.CoreFeedbackBuild(), fex.DefaultBuild()
        self.assertNotIn(plan.profile, fex.options.fex_profiles()[1])
        self.assertNotEqual(plan.series_sha256, base.series_sha256)
        self.assertEqual(plan.targets['wow64'], base.targets['wow64'])
        self.assertEqual(plan.recipes['wow64'].script, base.recipes['wow64'].script)
        self.assertEqual(plan.targets['wow64']['count'], 57)
        self.assertEqual(plan.recipes['arm64ec'].counts, self.plan.counts)
        self.assertEqual(len(plan.recipes['arm64ec'].sources), 5)
        self.assertTrue(plan.recipes['arm64ec'].script.startswith(self.plan.script))
        self.assertNotIn(b'core6.profdata', base.recipes['arm64ec'].script)
        self.assertNotIn(b'core6.profdata', fex.WideLTOBuild().script)
        self.assertEqual(plan.targets['arm64ec']['module'], plan.extra['module'])
        self.assertEqual(hashlib.sha256(plan.core_counts).hexdigest(),
                         'b16bbf884be59457c71b9901ecccab472ea2eab52d7da9a1c638305d7361c290')
        records = plan.core_counts.split(b'\n\n')
        counts = []
        for record in records:
            name, fields = record.split(b'\n# Func Hash:\n')
            self.assertNotIn(name.splitlines()[-1], self.plan.counts['arm64ec'].splitlines())
            size, values = fields.split(b'\n# Num Counters:\n')[1].split(b'\n# Counter Values:\n')
            counts.append(len(values.splitlines()))
            self.assertEqual(counts[-1], int(size))
        self.assertEqual(counts, [4, 3, 6, 91, 31, 5])
        self.assertEqual(sum(counts), 140)
        with patch.object(plan.recipes['wow64'], 'check') as check:
            plan.check(self.root, 'wow64', b'fixture')
            check.assert_called_once_with(self.root, 'wow64', b'fixture')

    def test_core_feedback_rejects_changed_or_missing_input(self):
        directory = Path(fex.__file__).with_name('FEX')
        shutil.copytree(directory, self.root / 'FEX')
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ['core6.json', 'core6.txt', 'core6.cmake']:
                path = self.root / 'FEX' / name
                original = path.read_bytes()
                path.write_bytes(original + b' ')
                with self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.CoreFeedbackBuild()
                path.unlink()
                with self.assertRaisesRegex(ValueError, 'regular file'):
                    fex.CoreFeedbackBuild()
                fex.DefaultBuild()
                path.symlink_to(directory / name)
                with self.assertRaisesRegex(ValueError, 'regular file'):
                    fex.CoreFeedbackBuild()
                path.unlink()
                path.write_bytes(original)
            path = self.root / 'FEX' / 'core6.json'
            config = json.loads(path.read_bytes())
            config['base'] = self.plan.series_sha256
            path.write_text(json.dumps(config))
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            with patch.object(fex.CoreFeedbackBuild, 'extension_sha256', digest):
                with self.assertRaisesRegex(ValueError, 'default'):
                    fex.CoreFeedbackBuild()

    def test_core_feedback_checks_the_restored_source_before_generating_profiles(self):
        plan = fex.CoreFeedbackBuild()
        source = self.root / 'FEX/FEXCore/Source/Interface/Core/Core.cpp'
        source.parent.mkdir(parents=True)
        source.write_text('different source')
        with patch.object(fex.subprocess, 'run') as run, self.assertRaisesRegex(ValueError, 'SHA-256'):
            plan.prepare(self.root / 'out', 'arm64ec', self.root, {})
        run.assert_not_called()
        self.assertFalse((self.root / 'out').exists())

    def test_core_feedback_preserves_the_two_distinct_merges(self):
        plan = fex.CoreFeedbackBuild()
        build = self.root / 'out'
        core = self.root / 'FEX/FEXCore/Source/Interface/Core/Core.cpp'
        with patch.object(fex.fetch_inputs, '_verify') as verify, patch.object(fex.subprocess, 'run') as run:
            plan.prepare(build, 'arm64ec', self.root, {})
            self.assertEqual([call.args for call in verify.call_args_list], [
                (core, plan.extra['source']),
                (build / 'cold.profdata', self.plan.targets['arm64ec']['profile']),
                (build / 'core6.profdata', plan.extra['profile'])])
            self.assertEqual([call.args[0] for call in run.call_args_list], [
                [self.root / 'llvm-profdata', 'merge', '-o', build / 'cold.profdata', build / 'counts.txt'],
                [self.root / 'llvm-profdata', 'merge', '-o', build / 'core6.profdata', build / 'core6.txt']])
            self.assertTrue(all(call.kwargs['check'] for call in run.call_args_list))
            self.assertEqual((build / 'core6.txt').read_bytes(), plan.core_counts)
            self.assertEqual((build / 'counts.txt').read_bytes(), self.plan.counts['arm64ec'])

    def test_core_feedback_is_native_and_source_specific(self):
        build = self.root / 'out'
        plan = fex.CoreFeedbackBuild()
        rows = self.commands(build, 'arm64ec')
        index = len(self.plan.sources)
        for i, row in enumerate(rows):
            obj = build / row['output']
            obj.parent.mkdir(parents=True, exist_ok=True)
            obj.write_bytes(b'A\xa6')
            args = shlex.split(row['command'])[:-2]
            if i == index:
                row['file'] = str(self.root / 'FEX/FEXCore/Source/Interface/Core/Core.cpp')
                args += ['-fprofile-instr-use=' + str(build / 'core6.profdata'),
                         '-Werror=profile-instr-out-of-date', '-Werror=profile-instr-unprofiled']
            row['command'] = shlex.join(args + ['-o', row['output'], '-c', row['file']])

        def check():
            (build / 'compile_commands.json').write_text(json.dumps(rows))
            plan.check(build, 'arm64ec', b'fixture')

        with self.assertRaisesRegex(ValueError, 'Unexpected ARM64EC core feedback translator'):
            check()
        plan.extra['module'] = hashlib.sha256(b'fixture').hexdigest()
        check()
        for i, before, after in [(0, 'cold.profdata', 'core6.profdata'),
                                 (index, 'core6.profdata', 'cold.profdata'),
                                 (index, '-Werror=profile-instr-unprofiled', ''),
                                 (index, '-Werror=profile-instr-out-of-date', ''),
                                 (index, ' -o ', ' -flto=full -o '),
                                 (index, ' -o ', ' -Wno-profile-instr-unprofiled -o '),
                                 (index, ' -o ', ' -Wno-error=profile-instr-out-of-date -o '),
                                 (index, ' -o ', ' -w -o '),
                                 (index, ' -o ', ' @other-options -o '),
                                 (index, 'Core/Core.cpp', 'Core/Another.cpp'),
                                 (index + 1, ' -o ', ' -fprofile-instr-use=unexpected -o ')]:
            original = rows[i]['command']
            rows[i]['command'] = original.replace(before, after)
            self.assertNotEqual(rows[i]['command'], original)
            with self.subTest(arg=before, replacement=after), self.assertRaises(ValueError):
                check()
            rows[i]['command'] = original
        row = rows[index + 1]
        duplicate = dict(row, file=rows[index]['file'],
                         command=row['command'].replace(row['file'], rows[index]['file']))
        rows[index + 1] = duplicate
        with self.assertRaisesRegex(ValueError, 'feedback command'):
            check()
        rows[index + 1] = row
        (build / rows[index + 1]['output']).write_bytes(b'BC\xc0\xde')
        with self.assertRaisesRegex(ValueError, 'native'):
            check()

    def test_lto_configuration_extends_only_the_pinned_base(self):
        plan = fex.LTOBuild()
        self.assertNotIn(plan.profile, fex.options.fex_profiles()[1])
        self.assertNotEqual(plan.series_sha256, self.plan.series_sha256)
        self.assertEqual(plan.counts, self.plan.counts)
        self.assertEqual(plan.sources, self.plan.sources)
        self.assertEqual(plan.targets, self.plan.targets)
        self.assertTrue(plan.script.startswith(self.plan.script))
        self.assertEqual({k: v['count'] for k, v in plan.link_targets.items()}, {'arm64ec': 2, 'wow64': 57})
        for kind in fex.MODULES:
            self.assertNotEqual(plan.link_targets[kind]['module'], self.plan.targets[kind]['module'])
            self.assertNotEqual(plan.link_targets[kind]['module'], fex.LinkLifetimeKit.modules[kind])
        shutil.copytree(Path(fex.__file__).with_name('FEX'), self.root / 'FEX')
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ('lto.json', 'lto.cmake'):
                path = self.root / 'FEX' / name
                original = path.read_bytes()
                path.write_bytes(original + b' ')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.LTOBuild()
                self.assertEqual(fex.ProfiledBuild().script, self.plan.script)
                path.write_bytes(original)
            path = self.root / 'FEX' / 'lto.json'
            obj = json.loads(path.read_bytes())
            obj['base'] = 'f' * 64
            path.write_text(json.dumps(obj))
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            with patch.object(fex.LTOBuild, 'recipe_sha256', digest), self.assertRaisesRegex(ValueError, 'configuration'):
                fex.LTOBuild()

    def test_default_binds_both_recipes_and_keeps_non_lto_rollback_independent(self):
        default = fex.DefaultBuild()
        self.assertNotIn(default.profile, fex.options.fex_profiles()[1])
        self.assertEqual(set(default.recipes), set(fex.MODULES))
        self.assertIs(type(default.recipes['arm64ec']), fex.ProfiledBuild)
        self.assertIs(type(default.recipes['wow64']), fex.LTOBuild)
        self.assertEqual(default.targets['arm64ec'], self.plan.targets['arm64ec'])
        self.assertEqual(default.targets['wow64'], fex.LTOBuild().link_targets['wow64'])
        self.assertNotEqual(default.targets['wow64']['module'], self.plan.targets['wow64']['module'])
        self.assertEqual(len({default.series_sha256, self.plan.series_sha256, fex.LTOBuild.recipe_sha256}), 3)
        for kind, recipe in default.recipes.items():
            self.assertEqual(recipe.counts, self.plan.counts)
            self.assertEqual(recipe.sources, self.plan.sources)
            self.assertEqual(b'-flto=full' in recipe.script, kind == 'wow64')
            with patch.object(recipe, 'prepare') as prepare, patch.object(recipe, 'check') as check:
                default.prepare(self.root, kind, self.root, {})
                default.check(self.root, kind, b'dll')
                prepare.assert_called_once_with(self.root, kind, self.root, {})
                check.assert_called_once_with(self.root, kind, b'dll')

        folder = self.root / 'FEX'
        shutil.copytree(Path(fex.__file__).with_name('FEX'), folder)
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ('default.json', 'lto.json', 'lto.cmake'):
                path = folder / name
                original = path.read_bytes()
                path.write_bytes(original + b' ')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.DefaultBuild()
                self.assertEqual(fex.ProfiledBuild().script, self.plan.script)
                path.write_bytes(original)
            path = folder / 'default.json'
            plan = json.loads(path.read_bytes())
            plan['arm64ec'], plan['wow64'] = plan['wow64'], plan['arm64ec']
            path.write_text(json.dumps(plan))
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            with patch.object(fex.DefaultBuild, 'series_sha256', digest), self.assertRaisesRegex(ValueError, 'recipes'):
                fex.DefaultBuild()

    def test_wide_lto_extends_the_verified_arm64ec_recipe_only(self):
        normal = fex.LTOBuild()
        wide = fex.WideLTOBuild()
        self.assertNotIn(wide.profile, fex.options.fex_profiles()[1])
        self.assertEqual(len({self.plan.series_sha256, normal.series_sha256, wide.series_sha256,
                              fex.DefaultBuild().series_sha256}), 4)
        self.assertEqual(wide.targets, normal.targets)
        self.assertEqual(wide.counts, normal.counts)
        self.assertEqual(wide.sources, normal.sources)
        self.assertTrue(wide.script.startswith(normal.script))
        self.assertEqual(wide.link_targets['wow64'], normal.link_targets['wow64'])
        self.assertEqual(wide.link_targets['arm64ec']['count'], 53)
        self.assertNotEqual(wide.link_targets['arm64ec']['module'], normal.link_targets['arm64ec']['module'])
        self.assertEqual(normal.link_targets['arm64ec']['count'], 2)
        origin = Path(fex.__file__).with_name('FEX')
        shutil.copytree(origin, self.root / 'FEX')
        with patch.object(fex, '__file__', str(self.root / 'translator.py')):
            for name in ('wide.json', 'wide.cmake'):
                path = self.root / 'FEX' / name
                original = path.read_bytes()
                path.write_bytes(original + b' ')
                with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'SHA-256'):
                    fex.WideLTOBuild()
                self.assertEqual(fex.LTOBuild().script, normal.script)
                self.assertEqual(fex.DefaultBuild().targets['wow64'], normal.link_targets['wow64'])
                path.unlink()
                path.symlink_to(origin / name)
                with self.assertRaisesRegex(ValueError, 'regular file'):
                    fex.WideLTOBuild()
                path.unlink()
                path.write_bytes(original)
            path = self.root / 'FEX' / 'wide.json'
            wrong = json.loads(path.read_bytes())
            wrong['base'] = self.plan.series_sha256
            path.write_text(json.dumps(wrong))
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            with patch.object(fex.WideLTOBuild, 'extension_sha256', digest), self.assertRaisesRegex(ValueError, 'configuration'):
                fex.WideLTOBuild()

    def test_default_rejects_a_wrong_wow64_selection_even_with_57_bitcode_objects(self):
        plan = fex.DefaultBuild()
        self.check_subset(plan, 'wow64', plan.recipes['wow64'].link_targets['wow64'], [
            'Interface/Core/DiskCache.cpp', 'Interface/Core/Interpreter/Fallbacks/InterpreterFallbacks.cpp',
            'Utils/FPState.cpp'])

    def test_wide_lto_rejects_replacing_any_native_arm64ec_unit(self):
        plan = fex.WideLTOBuild()
        self.check_subset(plan, 'arm64ec', plan.link_targets['arm64ec'], [
            'Common/JitSymbols.cpp', 'Interface/Core/DiskCache.cpp', 'Interface/Core/Core.cpp',
            'Interface/Core/Interpreter/Fallbacks/InterpreterFallbacks.cpp',
            'Utils/FPState.cpp', 'Utils/LongJump.cpp', 'Utils/Telemetry.cpp'])

    def check_subset(self, plan, kind, target, native):
        build = self.root / 'out'
        rows = self.commands(build, kind)
        root = build.parent / 'FEX/FEXCore/Source'
        data = b'linked test module'
        count = len(rows) - len(native)
        self.assertEqual(count, target['count'])
        names = sorted(Path(row['file']).relative_to(root).as_posix() for row in rows[:count])
        target['sources'] = hashlib.sha256(('\n'.join(names) + '\n').encode()).hexdigest()
        target['module'] = hashlib.sha256(data).hexdigest()
        for row, filename in zip(rows[count:], native):
            row['file'] = str(root / filename)

        def stage(indices):
            table = []
            for i, row in enumerate(rows):
                obj = build / row['output']
                obj.parent.mkdir(parents=True, exist_ok=True)
                obj.write_bytes(b'BC\xc0\xde' if i in indices else b'COFF')
                args = shlex.split(row['command'])[:-2]
                if i in indices:
                    args.append('-flto=full')
                cmd = shlex.join([*args, '-o', row['output'], '-c', row['file']])
                table.append(dict(row, command=cmd))
            (build / 'compile_commands.json').write_text(json.dumps(table))

        stage(range(count))
        plan.check(build, kind, data)
        with self.assertRaisesRegex(ValueError, 'LTO translator'):
            plan.check(build, kind, b'plain module')
        for other in range(count, len(rows)):
            stage([*range(count - 1), other])
            with self.subTest(other=other), self.assertRaisesRegex(ValueError, 'LTO sources'):
                plan.check(build, kind, data)

    def lto_commands(self, build):
        build.mkdir()
        kind = 'arm64ec'
        rows = self.commands(build, kind)
        # The fixture's first five rows receive profile feedback. Add the
        # other IR source so the selected pair straddles that boundary.
        ir = build.parent / 'FEX/FEXCore/Source/Interface/IR'
        rows[5]['file'] = str(ir / 'IRDumper.cpp')
        for row in rows:
            obj = build / row['output']
            obj.parent.mkdir(parents=True, exist_ok=True)
            args = shlex.split(row['command'])[:-2]
            if Path(row['file']).name in ('RegisterAllocationPass.cpp', 'IRDumper.cpp'):
                args.append('-flto=full')
                obj.write_bytes(b'BC\xc0\xde')
            else:
                obj.write_bytes(b'COFF')
            row['command'] = shlex.join([*args, '-o', row['output'], '-c', row['file']])
        return rows

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS scratch aliases')
    def test_lto_files_and_commands_may_use_different_system_scratch_prefixes(self):
        plan = fex.LTOBuild()
        data = b'test module'
        plan.link_targets['arm64ec']['module'] = hashlib.sha256(data).hexdigest()
        for short in (Path('/tmp'), Path('/var')):
            private = Path('/private') / short.name
            if short.resolve() != private:
                continue
            scratch = short / 'tmp' if short.name == 'var' else short
            with self.subTest(root=short), tempfile.TemporaryDirectory(dir=scratch) as tmp:
                build = Path(tmp).resolve() / 'out'
                rows = self.lto_commands(build)
                table = build / 'compile_commands.json'
                for field in ('file', 'command'):
                    for row in rows:
                        row[field] = row[field].replace(str(private) + '/', str(short) + '/')
                    table.write_text(json.dumps(rows))
                    plan.check(build, 'arm64ec', data)
                    # IRDumper has no profile. Its path still needs full validation.
                    original = rows[5][field]
                    for changed in ('/another/', '/work/../', '/./', '//'):
                        rows[5][field] = original.replace('/FEX/', changed + 'FEX/')
                        table.write_text(json.dumps(rows))
                        with self.assertRaises(ValueError):
                            plan.check(build, 'arm64ec', data)
                    rows[5][field] = original

    def test_lto_rejects_wrong_modes_changed_units_and_wrong_binary(self):
        build = self.root / 'out'
        plan = fex.LTOBuild()
        kind = 'arm64ec'
        rows = self.lto_commands(build)
        ir = build.parent / 'FEX/FEXCore/Source/Interface/IR'
        table = build / 'compile_commands.json'
        table.write_text(json.dumps(rows))
        data = b'test module'
        plan.link_targets[kind]['module'] = hashlib.sha256(data).hexdigest()
        plan.check(build, kind, data)
        with self.assertRaisesRegex(ValueError, 'LTO translator'):
            plan.check(build, kind, data + b'x')
        with self.assertRaisesRegex(ValueError, 'optimized translator'):
            self.plan.check(build, kind, data)
        # Unprofiled native units also require canonical relative names.
        native = rows[6]
        for change in ('./', '/', '../'):
            for attr, token in (('file', '/Source/'), ('output', 'obj/')):
                updated = {k: native[k].replace(token, token + change) for k in (attr, 'command')}
                table.write_text(json.dumps([*rows[:6], dict(native, **updated), *rows[7:]]))
                with self.subTest(attr=attr, change=change), self.assertRaises(ValueError):
                    plan.check(build, kind, data)
        target = rows[5]
        for source in ('Other.cpp', 'Passes/RegisterAllocationPass.cpp'):
            name = str(ir / source)
            command = shlex.join([*shlex.split(target['command'])[:-1], name])
            table.write_text(json.dumps([*rows[:5], dict(target, file=name, command=command), *rows[6:]]))
            with self.subTest(source=source), self.assertRaisesRegex(ValueError, 'LTO source'):
                plan.check(build, kind, data)
        for change in (dict(file=str(ir / 'Other.cpp')),
                       dict(command=target['command'].replace('-flto=full', '-flto=thin')),
                       dict(command=target['command'] + ' -fno-lto'),
                       dict(output='../unexpected.obj')):
            table.write_text(json.dumps([*rows[:5], dict(target, **change), *rows[6:]]))
            with self.subTest(change=change), self.assertRaises(ValueError):
                plan.check(build, kind, data)
        table.write_text(json.dumps(rows + [dict(target, output='wrapper.obj')]))
        with self.assertRaisesRegex(ValueError, 'outside'):
            plan.check(build, kind, data)
        table.write_text(json.dumps(rows))
        (build / target['output']).write_bytes(b'COFF')
        with self.assertRaisesRegex(ValueError, 'LTO mode'):
            plan.check(build, kind, data)

    def test_lifetime_trial_reuses_feedback_but_never_the_ordinary_module_pin(self):
        with patch.object(fex.LinkLifetimeKit, '_load'):
            trial = fex.LinkLifetimeKit(self.root)
        self.assertIs(type(trial.recipe), fex.ProfiledBuild)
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
