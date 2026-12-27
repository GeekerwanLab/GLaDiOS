# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the project generator on a synthetic source tree without Xcode."""
import contextlib
import copy
import io
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import stat
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / 'Tools/Build/project.py'
PROJECT = Path('app/Madeira.xcodeproj/project.pbxproj')
STOCK = {
    'rootObject': 'root',
    'objects': {
        'root': {'isa': 'PBXProject', 'mainGroup': 'main'},
        'main': {'isa': 'PBXGroup', 'children': []},
        'app': {'isa': 'PBXNativeTarget', 'name': 'Madeira',
                'buildConfigurationList': 'configs', 'buildPhases': ['sources']},
        'helper': {'isa': 'PBXNativeTarget', 'name': 'MadeiraJITHelper',
                   'buildConfigurationList': 'configs'},
        'configs': {'isa': 'XCConfigurationList', 'buildConfigurations': []},
        'sources': {'isa': 'PBXSourcesBuildPhase', 'files': []},
    },
}


class ProjectGenerationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        self.stock = copy.deepcopy(STOCK)
        self.root = base / 'repo'
        self.script = self.root / 'Tools/Build/project.py'
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(SCRIPT, self.script)
        self.script.with_name('stores.py').write_text('def prune_project(objects): pass\n')
        self.native = base / 'native'
        self.copies = self.native / 'app/GLaDiOS'
        self.target = self.native / PROJECT
        self.target.parent.mkdir(parents=True)
        self.target.write_bytes(b'old project')
        self.env = {'IDECK_WORK': str(base / 'work'), 'IDECK_STOCK': str(base / 'stock'),
                    'IDECK_NATIVE': str(self.native), 'IDECK_BUILD_ROOT': str(base)}
        self.headers = [Path('Runtime/Files/DeckCompression') / name
                        for name in ('DeckCompression.h', 'module.modulemap')]
        self.sources = [Path('App') / f'File{i}.swift' for i in range(10)]
        self.sources += [Path('Core/Shared.swift'), Path('Runtime/MacLab/DeckSession.swift'),
                         Path('Runtime/MacLab/DeckTouch.swift')]
        for part in self.headers + self.sources:
            src = self.root / part
            src.parent.mkdir(parents=True, exist_ok=True)
            src.write_bytes(str(part).encode())

    def generate(self):
        self.stdout = io.StringIO()
        with patch.dict(os.environ, self.env), contextlib.redirect_stdout(self.stdout), \
                patch('subprocess.check_output', return_value=json.dumps(self.stock).encode()):
            runpy.run_path(str(self.script))

    def install_catalog(self):
        module = SCRIPT.with_name('option_catalog.py')
        shutil.copyfile(module, self.script.with_name(module.name))
        source = self.native / 'app/Madeira/ConfigCatalog.generated.swift'
        source.parent.mkdir()
        rows = [f'        ConfigOption(key: "key{i}", title: "", kind: .bool, defaultValue: "0", '
                'category: "App", note: "", choices: [], sources: []),\n' for i in range(33)]
        source.write_text('extension ConfigCatalog {\n    static let generated: [ConfigOption] = [\n'
                          + ''.join(rows) + '    ]\n}\n')
        objects = self.stock['objects']
        objects['main']['children'].append('madeira')
        objects['madeira'] = dict(isa='PBXGroup', path='Madeira', sourceTree='<group>', children=['catalog'])
        objects['catalog'] = dict(isa='PBXFileReference', path=source.name, sourceTree='<group>')
        objects['entry'] = dict(isa='PBXBuildFile', fileRef='catalog')
        objects['sources']['files'].append('entry')
        return source

    def test_only_compile_reference_moves_and_stays_current(self):
        source = self.install_catalog()
        initial = source.read_bytes()
        self.generate()
        objects = plistlib.loads(self.target.read_bytes())['objects']
        self.assertEqual(objects['sources']['files'].count('entry'), 1)
        self.assertEqual(objects['sources']['files'][0], 'entry')
        compiled = source.parent / objects['catalog']['path']
        self.assertEqual(compiled, source.parent / 'GLaDiOSGenerated' / source.name)
        self.assertEqual(source.read_bytes(), initial)
        self.assertEqual(compiled.read_bytes().count(b'ConfigOption(key:'), 33)
        self.assertEqual(compiled.read_bytes().count(b'private static func '), 3)
        stamps = [(p.stat().st_ino, p.stat().st_mtime_ns) for p in (compiled, self.target)]
        self.generate()
        self.assertEqual(stamps, [(p.stat().st_ino, p.stat().st_mtime_ns) for p in (compiled, self.target)])
        source.write_bytes(initial.replace(b'key31', b'new31'))
        self.generate()
        self.assertIn(b'new31', compiled.read_bytes())
        self.assertNotIn(b'key31', compiled.read_bytes())
        for unknown in (initial.replace(b'\n', b'\r\n'), initial.replace(b'title: ""', b'title: #function', 1)):
            source.write_bytes(unknown)
            self.generate()
            self.assertEqual(plistlib.loads(self.target.read_bytes())['objects']['catalog']['path'], source.name)
            self.assertEqual(source.read_bytes(), unknown)

    def test_shared_catalog_or_redirected_output_does_not_change_project(self):
        source = self.install_catalog()
        objects = self.stock['objects']
        objects['other'] = dict(isa='PBXSourcesBuildPhase', files=['entry'])
        with self.assertRaises(ValueError):
            self.generate()
        del objects['other']
        (source.parent / 'GLaDiOSGenerated').symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.generate()
        self.assertFalse((self.root / source.name).exists())
        self.assertEqual(self.target.read_bytes(), b'old project')

    def test_unchanged_files_are_reused(self):
        self.generate()
        objects = plistlib.loads(self.target.read_bytes())['objects']
        refs = [objects[key]['fileRef'] for key in objects['sources']['files']]
        self.assertEqual([objects[ref]['path'] for ref in refs], list(map(str, self.sources)))
        files = [self.target]
        for part in self.headers + self.sources:
            dest = self.copies / part
            self.assertEqual(dest.read_bytes(), (self.root / part).read_bytes())
            files.append(dest)
        for path in files:
            os.utime(path, (100, 100))
        before = [(p.stat().st_ino, p.stat().st_mtime_ns) for p in files]
        self.generate()
        self.assertEqual([(p.stat().st_ino, p.stat().st_mtime_ns) for p in files], before)

    def test_missing_project_is_rebuilt_from_stock(self):
        self.generate()
        out = self.target.read_bytes()
        self.target.unlink()
        self.target.parent.rmdir()
        self.generate()
        self.assertEqual(self.target.read_bytes(), out)
        self.assertIn('GLaDiOS 13 app and core files', self.stdout.getvalue())

    def test_same_size_and_time_do_not_hide_changes_and_modes_are_preserved(self):
        parts = self.headers + self.sources[:1]
        (self.root / parts[-1]).write_bytes(b'x' * (1024 * 1024) + b'A')
        default_mode = stat.S_IMODE(self.target.stat().st_mode)
        (self.root / parts[0]).chmod(0o700)
        self.target.chmod(0o640)
        existing_mode = stat.S_IMODE(self.target.stat().st_mode)
        self.generate()
        self.assertEqual(stat.S_IMODE(self.target.stat().st_mode), existing_mode)
        for part in parts:
            src, dest = self.root / part, self.copies / part
            self.assertEqual(stat.S_IMODE(dest.stat().st_mode), default_mode)
            dest.chmod(0o640)
            for path in (src, dest):
                os.utime(path, (100, 100))
        self.generate()
        for part in parts:
            src = self.root / part
            with src.open('r+b') as stream:
                stream.seek(-1, os.SEEK_END)
                stream.write(b'!')
            os.utime(src, (100, 100))
        self.generate()
        for part in parts:
            dest = self.copies / part
            self.assertEqual(dest.read_bytes(), (self.root / part).read_bytes())
            self.assertEqual(stat.S_IMODE(dest.stat().st_mode), existing_mode)

    def test_missing_last_source_leaves_existing_copies_alone(self):
        self.generate()
        first = self.copies / self.sources[0]
        before = first.read_bytes()
        (self.root / self.sources[0]).write_bytes(b'new content')
        (self.root / self.sources[-1]).unlink()
        with self.assertRaises(FileNotFoundError):
            self.generate()
        self.assertEqual(first.read_bytes(), before)

    def test_missing_module_map_fails_before_copying(self):
        (self.root / self.headers[-1]).unlink()
        with self.assertRaises(FileNotFoundError):
            self.generate()
        self.assertFalse(self.copies.exists())

    def test_missing_source_tree_cannot_drop_existing_references(self):
        self.generate()
        before = self.target.read_bytes()
        (self.root / 'Core').rename(self.root / 'unavailable')
        with self.assertRaisesRegex(FileNotFoundError, 'Core'):
            self.generate()
        self.assertEqual(self.target.read_bytes(), before)
        self.assertEqual(self.stdout.getvalue(), '')

    def test_duplicate_names_fail_before_copying(self):
        (self.root / 'Core/File0.swift').touch()
        with self.assertRaises(AssertionError):
            self.generate()
        self.assertFalse(self.copies.exists())

    def test_interrupted_copy_preserves_old_file_and_removes_temporary(self):
        self.generate()
        dest = self.copies / self.headers[0]
        before = dest.read_bytes()
        siblings = set(dest.parent.iterdir())
        (self.root / self.headers[0]).write_bytes(b'new content')

        def interrupt(src, output, length):
            output.write(src.read(1))
            raise OSError('interrupted')

        with patch('shutil.copyfileobj', side_effect=interrupt):
            with self.assertRaisesRegex(OSError, 'interrupted'):
                self.generate()
        self.assertEqual(dest.read_bytes(), before)
        self.assertEqual(set(dest.parent.iterdir()), siblings)

    def test_failed_project_replace_keeps_original_and_reports_no_success(self):
        self.generate()
        self.target.write_bytes(b'old project')
        with patch('os.replace', side_effect=OSError('replace failed')):
            with self.assertRaisesRegex(OSError, 'replace failed'):
                self.generate()
        self.assertEqual(self.target.read_bytes(), b'old project')
        self.assertEqual(list(self.target.parent.iterdir()), [self.target])
        self.assertEqual(self.stdout.getvalue(), '')

    def test_cleanup_failure_preserves_write_error(self):
        with patch('shutil.copyfileobj', side_effect=OSError('disk full')), \
                patch.object(Path, 'unlink', side_effect=OSError('cleanup failed')):
            with self.assertRaisesRegex(OSError, 'disk full'):
                self.generate()
        self.assertEqual(self.target.read_bytes(), b'old project')
