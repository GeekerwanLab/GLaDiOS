"""Exercise the public release asset fallback without GitHub or a developer cache."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Event
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/Build"))
import engine_download as engine


class EngineDownloadTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.data = b'a' * engine.CHUNK + b'b' * engine.CHUNK + b'last'
        self.sha = hashlib.sha256(self.data).hexdigest()
        self.tag = 'build-deps-1023-arm64-' + self.sha
        self.dest = Path(tmp.name) / ('iDeck-engine-1023-arm64-' + self.sha + '.zip')
        self.asset = dict(
            id=123, state='uploaded', name=self.dest.name,
            size=len(self.data), digest='sha256:' + self.sha,
            browser_download_url='https://github.com/GeekerwanLab/GLaDiOS/releases/download/' + self.tag + '/' + self.dest.name,
        )
        self.sums = dict(id=124, state='uploaded', name='SHA256SUMS', size=100)
        self.release = dict(tag_name=self.tag, draft=False, prerelease=True, assets=[self.sums, self.asset])
        self.spans = []

    def fetch(self, read):
        def request(url, env, span=None):
            if span is None:
                return json.dumps(self.release).encode()
            self.spans.append(span)
            return read(*span)

        with patch.object(engine, '_request', request), patch('time.sleep'):
            engine.download(self.tag, self.dest, len(self.data), self.sha, {})

    def test_reassembles_out_of_order_including_short_tail_with_sibling_sha256sums(self):
        second = Event()

        def read(first, last):
            if first == 0:
                self.assertTrue(second.wait(3))
            elif first == engine.CHUNK:
                second.set()
            return self.data[first:last + 1]

        self.fetch(read)
        n = engine.CHUNK
        self.assertCountEqual(self.spans, [(0, n - 1), (n, 2 * n - 1), (2 * n, len(self.data) - 1)])
        self.assertEqual(self.dest.read_bytes(), self.data)

    def test_single_range_retries_only_the_requested_interval(self):
        short = subprocess.CompletedProcess([], 0, b'x')
        ok = subprocess.CompletedProcess([], 0, b'xyz')
        with patch.object(engine.subprocess, 'run', side_effect=[
                subprocess.TimeoutExpired('curl', 1), short, ok]) as get, patch('time.sleep'):
            self.assertEqual(engine._request('https://example.invalid/asset', {}, (4, 6)), b'xyz')
            self.assertEqual(get.call_count, 3)
            for entry in get.call_args_list:
                self.assertEqual(entry.args[0][0], 'curl')
                self.assertIn('Range: bytes=4-6', entry.args[0])
                self.assertEqual(entry.kwargs['stderr'], subprocess.DEVNULL)

    def test_wrong_release_digest_stops_before_asset_requests(self):
        self.asset['digest'] = 'sha256:' + '0' * 64
        with self.assertRaises(ValueError):
            self.fetch(lambda *_: self.fail('unexpected asset request'))
        self.assertFalse(self.spans)
        self.assertFalse(self.dest.exists())

    def test_failed_range_leaves_no_partial_file(self):
        def read(first, last):
            if first == engine.CHUNK:
                raise ValueError('interrupted')
            return self.data[first:last + 1]

        with self.assertRaises(ValueError):
            self.fetch(read)
        self.assertIn((engine.CHUNK, 2 * engine.CHUNK - 1), self.spans)
        self.assertFalse(self.dest.exists())

    def test_corruption_even_with_correct_size_is_rejected(self):
        with self.assertRaises(ValueError):
            self.fetch(lambda first, last: b'x' * (last - first + 1))
        self.assertTrue(self.spans)
        self.assertFalse(self.dest.exists())
