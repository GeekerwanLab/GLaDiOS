# SPDX-License-Identifier: GPL-3.0-only
"""Keep the default and optional MMDevAPI modules in sync for every guest."""
from hashlib import sha256
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
import media_audio


class AudioPackaging(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.build = self.root / 'audio'
        self.app = self.root / 'test.app'
        self.expected = {}
        for arch in ('arm64ec', 'aarch64', 'i386'):
            folder = arch + '-windows'
            for base in self.build, self.app:
                (base / folder).mkdir(parents=True)
            for dll in ('mmdevapi.dll', 'mmdevapi-spatial.dll'):
                key = folder + '/' + dll
                data = bytes(64) + b'Wine builtin DLL\0' + key.encode()
                (self.build / key).write_bytes(data)
                (self.app / key).write_bytes(b'old')
                self.expected[key] = sha256(data).hexdigest()
        self.last = 'i386-windows/mmdevapi-spatial.dll'

    def stage(self, wrong_arch=False, wrong_import=False):
        def signature(path, tool):
            return 'other' if wrong_arch and path == self.build / self.last else path.parent.name

        def imports(tool, path):
            return {'unexpected'} if wrong_import and path == self.build / self.last else {'expected'}

        with patch.object(media_audio.runpy, 'run_path', return_value={'signature': signature}), \
                patch.object(media_audio, 'imports', imports):
            return media_audio.stage(self.root, self.root, self.build, self.app)

    def test_replaces_all_six(self):
        self.assertEqual(self.stage(), self.expected)
        for key, digest in self.expected.items():
            self.assertEqual(sha256((self.app / key).read_bytes()).hexdigest(), digest)

    def test_failure_keeps_originals(self):
        for error in ('wrong_arch', 'wrong_import', 'stub', 'missing'):
            with self.subTest(error=error):
                if error == 'stub':
                    (self.build / self.last).write_bytes(b'wrong stub')
                elif error == 'missing':
                    (self.build / self.last).unlink()
                with self.assertRaisesRegex(ValueError, self.last):
                    self.stage(error == 'wrong_arch', error == 'wrong_import')
                for key in self.expected:
                    self.assertEqual((self.app / key).read_bytes(), b'old')

    def test_imports_preserve_dll_and_symbol(self):
        output = ('  Name: ole32.dll\n  Symbol: CoCreateInstance (15)\n'
                  '  Name: USER32.DLL\n  Symbol: GetMessageW (8)\n')
        with patch.object(media_audio.subprocess, 'check_output', return_value=output):
            self.assertEqual(media_audio.imports('readobj', 'mmdevapi.dll'),
                             {('ole32.dll', 'CoCreateInstance'), ('user32.dll', 'GetMessageW')})
