"""Small fixtures only. No network, user cache or GitHub account needed."""
import errno
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
import engine_cache
import fetch_inputs as fetch


class FetchInputsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.cache = Path(temporary.name) / "cache"
        self.cache.mkdir()
        self.source, self.ipa, self.engine, self.mingw, self.bison = self.paths = tuple(
            self.cache / name for name in (fetch.SOURCE, fetch.IPA, engine_cache.FILENAME,
                                           fetch.MINGW, fetch.BISON))
        self.data = {p.name: p.name.encode() for p in self.paths}
        for module, key, path in ((fetch, "SOURCE_SHA256", self.source), (fetch, "IPA_SHA256", self.ipa),
                                  (engine_cache, "SHA256", self.engine), (fetch, "MINGW_SHA256", self.mingw),
                                  (fetch, "BISON_SHA256", self.bison)):
            self.mock(module, key, hashlib.sha256(self.data[path.name]).hexdigest())
        self.mock(fetch.time, "sleep")
        self.run = self.mock(fetch.subprocess, "run")
        self.run.side_effect = self.download

    def mock(self, module, key, *args):
        change = patch.object(module, key, *args)
        self.addCleanup(change.stop)
        return change.start()

    def download(self, cmd, **kwargs):
        path = Path(cmd[cmd.index("--output") + 1])
        self.assertEqual(path.parent.parent, self.cache)
        self.assertEqual(kwargs["stderr"], subprocess.DEVNULL)
        self.assertEqual(kwargs["stdout"], subprocess.DEVNULL)
        self.assertEqual(cmd[:2], ["curl", "-q"])
        urls = {
            fetch.MINGW: fetch.MINGW_URL,
            fetch.BISON: fetch.BISON_URL,
            self.engine.name: fetch.RELEASES_BASE + fetch.ENGINE_TAG + "/" + self.engine.name,
        }
        self.assertEqual(cmd[-1], urls.get(path.name, fetch.PUBLIC + path.name))
        path.write_bytes(self.data[path.name])
        return subprocess.CompletedProcess(cmd, 0)

    def test_download_then_reuse(self):
        self.assertEqual(fetch.resolve(self.cache), self.paths)
        self.assertEqual(self.run.call_count, 5)
        self.assertEqual(set(self.cache.iterdir()), set(self.paths))
        self.run.reset_mock()
        for offline in (True, False):
            self.assertEqual(fetch.resolve(self.cache, offline), self.paths)
        self.run.assert_not_called()

    def test_offline_and_mismatched_cache_never_download_or_clobber(self):
        with self.assertRaisesRegex(ValueError, self.engine.name):
            fetch.resolve(self.cache, offline=True)
        self.engine.write_bytes(b"original")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            fetch.resolve(self.cache)
        self.assertEqual(self.engine.read_bytes(), b"original")
        self.run.assert_not_called()

    def test_no_symlinks_in_cache(self):
        self.source.symlink_to(self.engine)
        with self.assertRaises(ValueError):
            fetch.resolve(self.cache)
        self.assertTrue(self.source.is_symlink())
        self.run.assert_not_called()

    def test_failed_download_is_discarded(self):
        self.data[self.source.name] = b"truncated"
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            fetch.resolve(self.cache)
        self.assertEqual(list(self.cache.iterdir()), [])

    def disable_hard_links(self):
        self.mock(fetch.os, "link").side_effect = OSError(errno.EOPNOTSUPP, "no hard links")

    def test_failed_copy_allows_retry_and_offline_reuse(self):
        self.disable_hard_links()
        for path in self.paths[1:]:
            path.write_bytes(self.data[path.name])
        error = OSError(errno.ENOSPC, "disk full")

        def fail_copy(reader, writer, length):
            writer.write(reader.read(3))
            raise error

        with patch.object(shutil, "copyfileobj", fail_copy):
            with self.assertRaises(OSError) as raised:
                fetch.resolve(self.cache)
        self.assertIs(raised.exception, error)
        self.assertEqual(set(self.cache.iterdir()), set(self.paths[1:]))
        with self.assertRaisesRegex(ValueError, "离线缓存缺少 " + fetch.SOURCE):
            fetch.resolve(self.cache, offline=True)
        self.assertEqual(fetch.resolve(self.cache), self.paths)
        self.assertEqual(fetch.resolve(self.cache, offline=True), self.paths)
        self.assertEqual(self.run.call_count, 2)

    def test_fallback_uses_normal_file_creation_mode(self):
        self.disable_hard_links()
        self.source.write_bytes(b"source")
        reference = self.cache / "reference"
        with reference.open("xb"):
            pass
        self.source.chmod(0o600)
        target = self.cache / "target"
        fetch._publish(self.source, target)
        self.assertEqual(target.stat().st_mode, reference.stat().st_mode)

    def test_copy_cleans_up_errors_reported_on_close(self):
        self.disable_hard_links()
        self.source.write_bytes(b"source")

        def delayed_error(reader, writer, length):
            writer.write(reader.read(3))
            finish = getattr(writer, stage)

            def fail():
                finish()
                raise error

            self.mock(writer, stage, fail)

        self.mock(shutil, "copyfileobj", delayed_error)
        for stage in ("flush", "close"):
            with self.subTest(stage=stage):
                error = OSError(errno.EIO, stage)
                with self.assertRaises(OSError) as raised:
                    fetch._publish(self.source, self.cache / stage)
                self.assertIs(raised.exception, error)
                self.assertFalse((self.cache / stage).exists())

    def test_copy_preserves_concurrent_replacement_on_failure_and_retry(self):
        self.disable_hard_links()
        self.source.write_bytes(b"source")
        target = self.cache / "target"
        winner = self.cache / "winner"
        winner.write_bytes(b"other")

        def replace_then_fail(reader, writer, length):
            writer.write(reader.read(3))
            winner.replace(target)
            raise OSError(errno.ENOSPC, "disk full")

        self.mock(shutil, "copyfileobj", replace_then_fail)
        with self.assertRaises(OSError) as raised:
            fetch._publish(self.source, target)
        self.assertEqual(raised.exception.errno, errno.ENOSPC)
        self.assertEqual(target.read_bytes(), b"other")
        with self.assertRaises(FileExistsError):
            fetch._publish(self.source, target)
        self.assertEqual(target.read_bytes(), b"other")

    def test_engine_retry_recovers_after_segment_fallback_interruption(self):
        for p in (self.source, self.ipa, self.mingw, self.bison):
            p.write_bytes(self.data[p.name])

        def retry(cmd, **kwargs):
            if self.run.call_count == 1:
                Path(cmd[cmd.index("--output") + 1]).write_bytes(b"partial")
                raise subprocess.TimeoutExpired(cmd, 1)
            return self.download(cmd, **kwargs)

        self.run.side_effect = retry
        self.mock(fetch.engine_download, 'download').side_effect = fetch.engine_download.Interrupted()
        self.assertEqual(fetch.resolve(self.cache), self.paths)
        self.assertEqual(self.run.call_count, 2)

    def test_engine_timeout_falls_back_to_segments(self):
        for p in (self.source, self.ipa, self.mingw, self.bison):
            p.write_bytes(self.data[p.name])
        self.run.side_effect = subprocess.TimeoutExpired("curl", 1)

        def segments(tag, dest, size, digest, env):
            self.assertEqual((tag, dest.name), (fetch.ENGINE_TAG, self.engine.name))
            self.assertEqual(digest, engine_cache.SHA256)
            self.assertEqual(size, engine_cache.SIZE)
            dest.write_bytes(self.data[dest.name])

        self.mock(fetch.engine_download, 'download').side_effect = segments
        self.assertEqual(fetch.resolve(self.cache), self.paths)
        self.assertEqual(self.run.call_count, 1)
        self.assertEqual(self.engine.read_bytes(), self.data[self.engine.name])

    def test_compiler_required_offline_and_verified_before_use(self):
        for path in (self.source, self.ipa, self.engine):
            path.write_bytes(self.data[path.name])
        for tool in (self.mingw, self.bison):
            with self.assertRaisesRegex(ValueError, tool.name):
                fetch.resolve(self.cache, offline=True)
            tool.write_bytes(b'untrusted')
            with self.assertRaisesRegex(ValueError, 'SHA-256'):
                fetch.resolve(self.cache)
            self.assertEqual(tool.read_bytes(), b'untrusted')
            tool.write_bytes(self.data[tool.name])
        self.run.assert_not_called()

    def test_retries_are_bounded(self):
        self.run.side_effect = None
        self.run.return_value = subprocess.CompletedProcess([], 22, stderr=b"redirect details")
        with self.assertRaises(ValueError) as error:
            fetch.resolve(self.cache)
        self.assertNotIn("redirect", str(error.exception))
        self.assertEqual(self.run.call_count, 3)
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_concurrent_cache_write_is_never_replaced(self):
        def race(cmd, **kwargs):
            self.source.write_bytes(b"other")
            return self.download(cmd, **kwargs)

        self.run.side_effect = race
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            fetch.resolve(self.cache)
        self.assertEqual(self.source.read_bytes(), b"other")
