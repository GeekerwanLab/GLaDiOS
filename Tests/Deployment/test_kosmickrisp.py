"""Exercise the iOS driver overlay and cache without downloading Mesa or using a GPU."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools/Build'))
import kosmickrisp as kk


class KosmicKrispTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name).resolve()
        self.patches = self.root / 'build/mesa-ios/playport-patches'
        self.patches.mkdir(parents=True)
        for i in range(1, kk.BASE + 1):
            (self.patches / f'{i:04d}-stock.patch').touch()

    def test_only_extend_exact_stock_series(self):
        missing = self.patches / '0010-stock.patch'
        missing.unlink()
        with self.assertRaises(ValueError):
            kk.install_series(self.root)
        missing.touch()
        kk.install_series(self.root)
        files = kk.series(self.patches, 1, kk.COUNT)
        self.assertEqual(len(files), 50 + 3)
        changed = set()
        for entry in files[37:]:
            self.assertEqual(entry.read_bytes(), (kk.PATCHES / entry.name).read_bytes())
            stats = subprocess.check_output(['git', 'apply', '--numstat', '-z', entry], cwd=self.root)
            changed.update(row.split(b'\t', 2)[2].decode() for row in stats.split(b'\0') if row)
        self.assertEqual(changed, set(json.loads(kk.LOCK.read_bytes())['patched']))
        with self.assertRaises(ValueError):
            kk.install_series(self.root)

    def test_cache_key_tracks_source_and_sdk(self):
        kk.install_series(self.root)
        for stock in self.patches.glob('*-stock.patch'):
            stock.unlink()
        with patch.object(kk, 'PATCHES', self.patches):
            original = kk.key('27.1')
            self.assertNotEqual(original, kk.key('27.2'))
            entry = next(self.patches.glob('0040-*'))
            entry.write_bytes(entry.read_bytes() + b'\n')
            self.assertNotEqual(original, kk.key('27.1'))
            (self.patches / '0040-duplicate.patch').touch()
            with self.assertRaises(ValueError):
                kk.key('27.1')

    def test_offline_requires_the_exact_file(self):
        lock = self.root / 'test.json'
        lock.write_text(json.dumps({'files': {'mesa': {'url': 'https://example.org/a%2Bb.tar.gz',
                          'sha256': hashlib.sha256(b'original').hexdigest()}}, 'khronos': {}}))
        with patch.object(kk, 'LOCK', lock), patch.object(kk.fetch_inputs, '_fetch') as download:
            with self.assertRaises(ValueError):
                kk.resolve(self.root, True)
            file = self.root / 'KosmicKrisp/inputs/a+b.tar.gz'
            file.parent.mkdir(parents=True)
            file.write_bytes(b'other')
            with self.assertRaises(ValueError):
                kk.resolve(self.root, False)
            self.assertEqual(file.read_bytes(), b'other')
            file.write_bytes(b'original')
            self.assertEqual(kk.resolve(self.root, True), file.parent.parent)
            download.assert_not_called()

    @staticmethod
    def output(folder):
        for name, data in ((kk.DRIVER, 'KKIDECK-M263-A1 MADEIRA_KK_PC_SENTINEL_BYTES '
                           'MADEIRA_KK_ARCHIVE_CHUNK MADEIRA_KK_LIB_CACHE'),
                           (kk.SHIM, 'kk-retry: shim in front of KosmicKrisp'),
                           (kk.VERSION, kk.RELEASE), (kk.LICENSE, 'MIT')):
            (folder / name).parent.mkdir(exist_ok=True)
            (folder / name).write_text(data)

    @staticmethod
    def tool(*args, **kwargs):
        if args[:2] == ('xcrun', 'lipo'):
            return 'arm64'
        if args[:2] == ('xcrun', 'vtool'):
            return ' platform IOS\n minos 26.0'
        if args[0] == 'otool':
            target = args[-1].name if args[1] == '-D' else Path(kk.DRIVER).name
            return '@rpath/' + target
        if args[0] == 'nm':
            return '_vkGetInstanceProcAddr\n_vkGetDeviceProcAddr'
        return '27'

    def test_template_driver_never_counts_as_updated(self):
        self.output(self.root)
        (self.root / kk.VERSION).write_text(kk.RELEASE.replace('patches=53', 'patches=37'))
        with self.assertRaisesRegex(ValueError, '版本'):
            kk.verify_driver(self.root, self.root)
        (self.root / kk.VERSION).write_text(kk.RELEASE)
        (self.root / kk.DRIVER).write_text('old binary')
        with patch.object(kk, 'command', self.tool), self.assertRaisesRegex(ValueError, '补丁'):
            kk.verify_driver(self.root, self.root)

    def test_complete_cached_pair_and_corruption(self):
        app = self.root / 'app'
        app.mkdir()
        self.output(app)
        cache = self.root / 'cache'
        cache.mkdir()
        with patch.object(kk, 'command', self.tool), \
             patch.object(kk, 'build', side_effect=lambda *args: self.output(args[-1])) as build:
            expected = kk.stage(app, cache, native=self.root)
            for name in (kk.SHIM, kk.DRIVER, kk.VERSION):
                (app / name).write_text('old')
            self.assertEqual(kk.stage(app, cache), expected)
            self.assertEqual(kk.digests(app), expected)
            product = next(cache.iterdir())
            (product / kk.DRIVER).write_bytes(b'corrupt')
            with self.assertRaisesRegex(ValueError, '校验失败'):
                kk.stage(app, cache, native=self.root)
            self.assertEqual(kk.digests(app), expected)
            build.assert_called_once()

    def test_legacy_build_can_bootstrap_without_an_ipa(self):
        app = self.root / 'app'
        app.mkdir()
        self.output(app)
        cache = self.root / 'KosmicKrisp'
        cache.mkdir()
        with patch.object(kk, 'command', self.tool), patch.object(kk, 'resolve') as resolve, \
             patch.object(kk, 'stock_recipes', return_value=self.root) as restore, \
             patch.object(kk, 'build', side_effect=lambda *args: self.output(args[-1])) as build:
            self.assertEqual(kk.stage(app, cache), kk.digests(app))
            kk.stage(app, cache)
            resolve.assert_called_once_with(self.root, offline=False)
            restore.assert_called_once()
            build.assert_called_once()

    def test_external_llvm_must_match_mesa_abi(self):
        config = self.root / 'llvm-config'
        config.touch()
        with patch.dict('os.environ', {'KK_LLVM_CONFIG': str(config)}):
            with patch.object(kk, 'command', side_effect=['22.1.8', 'NO']):
                with self.assertRaisesRegex(ValueError, 'RTTI'):
                    kk.llvm_prefix(self.root, self.fail)
            with patch.object(kk, 'command', side_effect=['22.1.8', 'YES', str(self.root)]):
                self.assertEqual(kk.llvm_prefix(self.root, self.fail), self.root)

    def test_llvm_cache_rejects_changes_after_a_rebuild(self):
        def install(step, prefix):
            self.assertEqual(step, 'llvm')
            prefix.mkdir()
            (prefix / 'lib').write_bytes(b'library')
            (prefix / 'link').symlink_to('lib')

        with patch.dict('os.environ', {'KK_LLVM_CONFIG': ''}), patch.object(kk, 'command', self.tool):
            prefix = kk.llvm_prefix(self.root, install)
            self.assertEqual(kk.llvm_prefix(self.root, self.fail), prefix)
            (prefix / 'lib').write_bytes(b'changed')
            with self.assertRaisesRegex(ValueError, '校验失败'):
                kk.llvm_prefix(self.root, self.fail)
