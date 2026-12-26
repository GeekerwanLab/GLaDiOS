"""Exercise publisher hooks with real staged trees, synthetic archives and no network."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Tools/Build'))
import engine_snapshot
import sync_inputs as s
from build_lock import Lock, LOCK_PATH, runtime_key


class SyncTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(['git', *args], stderr=subprocess.PIPE).decode().strip()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(temp.name)
        for k in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY',
                  'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX', 'GIT_COMMON_DIR'):
            if k in os.environ:
                self.addCleanup(os.environ.__setitem__, k, os.environ.pop(k))
        self.git('init', '-q')
        self.git('config', 'core.hooksPath', '.git/no-hooks')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.org')
        self.git('config', 'commit.gpgsign', 'false')
        self.path = Path(LOCK_PATH)
        self.path.parent.mkdir(parents=True)
        self.cache = Path('.git/ideck-sync/objects')
        self.cache.mkdir(parents=True)
        for folder in s.FOLDERS:
            d = Path('Runtime') / folder
            d.mkdir(parents=True)
            (d / 'file.h').write_text('header')
        self.changes = Path('Runtime/changes.json')
        self.changes.write_text('{}')
        self.old = Lock(runtime_key(Path.cwd()), 'a'*64, 21)
        self.path.write_bytes(self.old.encode())
        self.git('add', '.')
        self.git('commit', '-qm', 'base')
        self.rev = self.git('rev-parse', 'HEAD')
        self.url = 'https://github.com/GeekerwanLab/GLaDiOS.git'
        self.new = Lock(self.old.runtime, 'b'*64, 81)

    def push(self, remote=None):
        head = self.git('rev-parse', 'HEAD')
        s.pre_push({}, self.cache, remote or self.url,
                   [f'refs/heads/main {head} refs/heads/main {self.rev}'])

    def test_stage_only_lock_and_verify_before_push(self):
        Path('other.txt').write_text('untracked')
        with patch.object(s, 'capture', return_value=self.new), patch.object(s, 'ensure') as check:
            s.prepare({}, self.cache)
            self.assertEqual(self.git('diff', '--cached', '--name-only'), LOCK_PATH)
            self.assertEqual(self.path.read_bytes(), self.new.encode())
            check.assert_not_called()
            self.git('commit', '-qm', 'new binary')
            archive = self.cache / self.new.filename
            archive.touch()
            self.push()
            check.assert_called_once_with(self.new.tag, self.new.filename, self.new.size,
                                          self.new.sha256, archive)

    def test_no_upload_to_other_remotes_or_on_delete(self):
        with patch.object(s, 'ensure') as check:
            self.push('https://github.com/GeekerwanLab/GLaDiOS-beta.git')
            self.push('git@github.com:Other/GLaDiOS')
            s.pre_push({}, self.cache, self.url, [f'(delete) {s.ZERO} refs/heads/main {self.rev}'])
            check.assert_not_called()

    def test_disallow_stale_push_or_failed_verification(self):
        with patch.object(s, 'ensure') as check:
            with patch.object(s, 'capture', return_value=self.new), self.assertRaises(ValueError):
                self.push()
            check.assert_not_called()
            check.side_effect = ValueError('missing private release')
            with patch.object(s, 'capture', return_value=self.old), self.assertRaisesRegex(ValueError, 'missing'):
                self.push()

    def test_ignore_app_and_locally_built_object(self):
        self.changes.write_text(json.dumps({'app/example.swift': {'after': 'x'},
                                            'build/ntdll-unix/virtual_ios.c': {'after': 'y'}}))
        self.git('add', self.changes)
        with patch.object(s, 'capture', return_value=self.old):
            s.prepare({}, self.cache)
        self.assertEqual(self.path.read_bytes(), self.old.encode())

    def test_block_unstaged_engine_and_protect_local_edits(self):
        self.changes.write_text(json.dumps({'dxmt/example.cpp': {'after': 'x'}}))
        with self.assertRaisesRegex(ValueError, '未暂存'):
            s.prepare({}, self.cache)
        self.path.write_text('manual')
        with self.assertRaisesRegex(ValueError, '未暂存'):
            s.prepare({}, self.cache)
        self.assertEqual(self.path.read_text(), 'manual')

    def test_engine_change_requires_matching_binary(self):
        self.changes.write_text(json.dumps({'dxmt/example.cpp': {'after': 'x'}}))
        self.git('add', self.changes)
        stale = Lock(runtime_key(Path.cwd()), self.old.sha256, self.old.size)
        with patch.object(s, 'capture', return_value=stale), self.assertRaisesRegex(ValueError, '未更新'):
            s.prepare({}, self.cache)
        with self.assertRaises(ValueError):
            s.tree_lock(self.git('write-tree'))
        self.assertEqual(s.changes_required({}, {'dxmt/example.cpp': 'x'}),
                         {'app/Madeira/libdxmt_combined.a'})
        with self.assertRaises(ValueError):
            s.changes_required({}, {'Base/patches/wine.patch': 'x'})

    def test_lock_values_are_never_paths_or_tags_from_git(self):
        for invalid in ('../../release', 'b'*63, 'B'*64):
            with self.assertRaises(ValueError):
                Lock(self.old.runtime, invalid, 22)
        with self.assertRaises(ValueError):
            Lock.parse(b'{"runtime": 1, "url":"other"}')


class SnapshotTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.cache = Path(temp.name).resolve()

    def make_archive(self, tail, corrupt=False):
        path = self.cache / 'test.zip'
        with zipfile.ZipFile(path, 'w') as z:
            z.writestr('one', b'same')
            z.writestr('two', bytes(1024 * 1024) + tail, compress_type=zipfile.ZIP_DEFLATED)
        if corrupt:
            # Keep the archive digest valid but invalidate the stored member's CRC.
            path.write_bytes(path.read_bytes().replace(b'same', b'edit', 1))
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        lock = Lock('1'*64, digest, path.stat().st_size)
        path.rename(self.cache / lock.filename)
        return lock

    def test_each_required_artifact_must_change(self):
        before, after = self.make_archive(b'a'), self.make_archive(b'b')

        def bounded(read):
            def checked(member, size=-1):
                self.assertTrue(0 < size <= 1024 * 1024)
                return read(member, size)
            return checked

        with patch.object(Path, 'read_bytes', side_effect=AssertionError('whole archive')), \
                patch.multiple(zipfile.ZipExtFile, read=bounded(zipfile.ZipExtFile.read),
                               read1=bounded(zipfile.ZipExtFile.read1)):
            s.check_rebuild(before, after, self.cache, {'two'})
            with self.assertRaisesRegex(ValueError, 'one'):
                s.check_rebuild(before, after, self.cache, {'one', 'two'})

    def test_rebuild_checks_only_required_members_after_archive_digest(self):
        before, after = self.make_archive(b'a'), self.make_archive(b'b', corrupt=True)
        s.check_rebuild(before, after, self.cache, {'two'})
        with self.assertRaises(zipfile.BadZipFile):
            s.check_rebuild(before, after, self.cache, {'one'})
        with self.assertRaises(KeyError):
            s.check_rebuild(before, after, self.cache, {'missing'})
        path = self.cache / after.filename
        original = path.rename(self.cache / 'original.zip')
        path.symlink_to(original)
        with self.assertRaisesRegex(ValueError, '缺少可校验'):
            s.check_rebuild(before, after, self.cache, {'two'})
        path.unlink()
        path.write_bytes(original.read_bytes() + b'extra')
        with self.assertRaisesRegex(ValueError, '缺少可校验'):
            s.check_rebuild(before, after, self.cache, {'two'})

    def test_snapshot_reuses_only_intact_cache_entries(self):
        def capture():
            return engine_snapshot.snapshot(self.cache, self.cache, self.cache, self.cache, '1'*64)

        with patch.object(engine_snapshot, 'pack'), \
                patch.object(engine_snapshot, 'graphics_binary', return_value=b'graphics'), \
                patch.object(Path, 'read_bytes', side_effect=AssertionError('whole archive')):
            lock = capture()
            target = self.cache / lock.filename
            inode = target.stat().st_ino
            with target.open('rb') as f:
                data = f.read()
            self.assertEqual(lock, Lock('1'*64, hashlib.sha256(data).hexdigest(), len(data)))
            self.assertEqual(capture(), lock)
            self.assertEqual(target.stat().st_ino, inode)
            target.write_bytes(bytes(lock.size))
            with self.assertRaisesRegex(ValueError, 'Incorrect data'):
                capture()
        self.assertEqual(target.read_bytes(), bytes(lock.size))
