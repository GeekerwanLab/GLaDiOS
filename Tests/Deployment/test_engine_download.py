"""Exercise the public release asset fallback without GitHub or a developer cache."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Barrier, Event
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
        def request(url, env, span=None, *, stop=None):
            if span is None:
                return json.dumps(self.release).encode()
            self.spans.append(span)
            return read(*span)

        with patch.object(engine, '_request', request):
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

    def test_blocked_first_range_bounds_all_unwritten_ranges(self):
        release = Event()
        full = Event()
        drained = Event()

        def read(first, last):
            if len(self.spans) >= 5:
                full.set()
            if first == 0:
                self.assertTrue(release.wait(5))
            elif last == len(self.data) - 1:
                drained.set()
            return self.data[first:last + 1]

        with patch.object(engine, 'CHUNK', 16 * 1024), ThreadPoolExecutor(1) as pool:
            download = pool.submit(self.fetch, read)
            try:
                self.assertTrue(full.wait(3))
                drained.wait(0.1)  # An eager reader reaches the last of 65 ranges.
                self.assertEqual(len(self.spans), 5)
            finally:
                release.set()
            download.result(timeout=3)
        self.assertEqual(self.dest.read_bytes(), self.data)

    def test_five_concurrent_ranges_refill_without_waiting_for_a_batch(self):
        started = Barrier(5, timeout=3)
        sixth = Event()

        def read(first, last):
            if first < 5 * engine.CHUNK:
                started.wait()
            if first == 4 * engine.CHUNK:
                self.assertTrue(sixth.wait(3))
            elif first == 5 * engine.CHUNK:
                sixth.set()
            return self.data[first:last + 1]

        with patch.object(engine, 'CHUNK', 16 * 1024):
            self.fetch(read)
        self.assertEqual(self.dest.read_bytes(), self.data)

    def test_later_failure_is_reported_while_first_range_is_blocked(self):
        started = Barrier(5, timeout=3)
        release = Event()
        finished = Event()

        def read(first, last):
            if first < 5 * engine.CHUNK:
                started.wait()
            if first == 0:
                self.assertTrue(release.wait(5))
                finished.set()
            elif first == engine.CHUNK:
                raise engine.Interrupted('second range')
            return self.data[first:last + 1]

        with patch.object(engine, 'CHUNK', 16 * 1024), ThreadPoolExecutor(1) as pool:
            download = pool.submit(self.fetch, read)
            try:
                with self.assertRaisesRegex(engine.Interrupted, 'second range'):
                    download.result(timeout=3)
                self.assertEqual(len(self.spans), 5)
                self.assertEqual(list(self.dest.parent.iterdir()), [])
            finally:
                release.set()
                self.assertTrue(finished.wait(3))

    def test_verified_download_replaces_only_the_private_curl_partial(self):
        original = self.dest.with_suffix('.original')
        stale = b'x' * len(self.data)
        original.write_bytes(stale)
        os.link(original, self.dest)
        self.fetch(lambda first, last: self.data[first:last + 1])
        self.assertEqual(self.dest.read_bytes(), self.data)
        self.assertEqual(original.read_bytes(), stale)

    def test_failed_range_stops_inflight_and_sleeping_retries(self):
        inflight, sleeping, release = Event(), Event(), Event()
        done = [Event(), Event()]
        attempts = []
        request = engine._request

        class ObserveBackoff(Event):
            def wait(self, timeout=None):
                sleeping.set()
                return super().wait(timeout)

        def run(cmd, **kwargs):
            header = next((s for s in cmd if s.startswith('Range: bytes=')), None)
            if header is None:
                return subprocess.CompletedProcess(cmd, 0, json.dumps(self.release).encode())
            part = int(header.split('=')[1].split('-')[0]) // engine.CHUNK
            attempts.append(part)
            if part == 0:
                inflight.set()
                self.assertTrue(release.wait(5))
            elif part == 2:
                self.assertTrue(inflight.wait(3) and sleeping.wait(3))
                raise OSError('failed third range')
            return subprocess.CompletedProcess(cmd, 22, b'')

        def observe(url, env, span=None, **kwargs):
            try:
                return request(url, env, span, **kwargs)
            finally:
                if span and span[0] < 2 * engine.CHUNK:
                    done[span[0] // engine.CHUNK].set()

        with patch.object(engine, 'Event', ObserveBackoff), patch.object(engine, '_request', observe), \
                patch.object(engine.subprocess, 'run', run):
            try:
                with self.assertRaises(engine.Interrupted):
                    engine.download(self.tag, self.dest, len(self.data), self.sha, {})
                self.assertTrue(done[1].wait(3))
                self.assertFalse(done[0].is_set())
                self.assertEqual(list(self.dest.parent.iterdir()), [])
            finally:
                release.set()
                self.assertTrue(done[0].wait(3))
        self.assertCountEqual(attempts, [0, 1, 2])

    def test_valid_existing_download_is_reused(self):
        self.dest.write_bytes(self.data)
        self.fetch(lambda *_: self.fail('unexpected asset request'))
        self.assertEqual(self.dest.read_bytes(), self.data)

    def test_single_range_retries_only_the_requested_interval(self):
        short = subprocess.CompletedProcess([], 0, b'x')
        ok = subprocess.CompletedProcess([], 0, b'xyz')
        stop = Event()
        with patch.object(engine.subprocess, 'run', side_effect=[
                subprocess.TimeoutExpired('curl', 1), short, ok]) as get, patch.object(stop, 'wait') as delay:
            self.assertEqual(engine._request('https://example.invalid/asset', {}, (4, 6), stop=stop), b'xyz')
            self.assertEqual([call.args[0] for call in delay.call_args_list], [2, 4])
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
        self.assertEqual(list(self.dest.parent.iterdir()), [])

    def test_corruption_even_with_correct_size_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            self.fetch(lambda first, last: b'x' * (last - first + 1))
        self.assertTrue(self.spans)
        self.assertEqual(list(self.dest.parent.iterdir()), [])

    def test_bad_digest_preserves_existing_partial_and_cleans_staging(self):
        self.dest.write_bytes(b'partial')
        with self.assertRaisesRegex(ValueError, 'SHA-256'):
            self.fetch(lambda first, last: b'x' * (last - first + 1))
        self.assertEqual(list(self.dest.parent.iterdir()), [self.dest])
        self.assertEqual(self.dest.read_bytes(), b'partial')
