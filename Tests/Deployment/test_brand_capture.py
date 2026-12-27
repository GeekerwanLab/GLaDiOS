# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the setup capture loop without Xcode or a simulator."""
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from Tests.Simulator import brand


class BrandCaptureTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.out = self.root / 'shots'
        self.trace = self.root / 'Library/Caches/IDeckWalk.json'
        self.trace.parent.mkdir(parents=True)
        self.info = dict(CFBundleIdentifier='local.ideck.preview', CFBundleExecutable='GLaDiOSPreview')
        self.now = 0
        self.launch_delay = 0
        self.tokens = []
        self.shots = []
        self.frames = iter(())
        self.compiled = self.verified = 0

    def sleep(self, seconds):
        self.now += seconds
        elapsed = self.now - self.started
        if elapsed >= 1:
            self.trace.write_text(json.dumps(dict(done=elapsed >= 3, steps=[dict(key=self.tokens[-1])])))

    def sim(self, action, *args, timeout=60):
        if action == 'list':
            return json.dumps({'devices': {'runtime': [{'udid': 'booted-preview'}]}})
        if action == 'get_app_container':
            return str(self.root)
        if action == 'launch':
            self.assertGreater(timeout, self.launch_delay)
            self.now += self.launch_delay
            self.started = self.now
            self.tokens.append(args[args.index('-DeckWalk') + 1])
        elif action == 'io':
            path = args[-1]
            if path.name.endswith('.last.png'):
                self.assertLessEqual(timeout, 2)
                path.write_bytes(b'old screen')
                return
            self.assertGreaterEqual(self.now - self.started, 3)
            self.assertAlmostEqual(timeout, brand.PAGE_TIMEOUT - (self.now - self.started))
            self.assertFalse(path.exists())
            self.shots.append(next(self.frames, b'mark'))
            path.write_bytes(self.shots[-1])
            if self.shots[-1] == b'partial':
                raise subprocess.TimeoutExpired('screenshot', timeout)
        else:
            self.assertEqual(action, 'install')

    def run_tool(self, cmd, **kwargs):
        if cmd[:2] == ['xcrun', 'swiftc']:
            self.compiled += 1
            self.checker = cmd[-1]
            return
        self.assertEqual(cmd[:2], [self.checker, self.root / 'GLaDiOSMark.png'])
        shots = list(cmd[-1].glob('*.png'))
        if cmd[-1] == self.out:
            self.assertTrue(kwargs['check'])
            self.assertCountEqual([s.stem for s in shots], brand.PAGES)
            self.verified += 1
            return
        self.assertEqual(len(shots), 1)
        frame = shots[0].read_bytes()
        if frame == b'error':
            return subprocess.CompletedProcess(cmd, 1, '', 'checker failed')
        if not frame.startswith(b'mark'):
            return subprocess.CompletedProcess(cmd, 1, 'Missing or unexpected GLaDiOS mark', '')
        return subprocess.CompletedProcess(cmd, 0, '', '')

    def capture(self, device='booted-preview'):
        (self.root / 'Info.plist').write_bytes(plistlib.dumps(self.info))
        argv = ['brand.py', '--app', str(self.root), '--out', str(self.out), '--device', device]
        with patch.object(sys, 'argv', argv), patch.object(brand, 'time') as clock, \
                patch.object(brand, 'sim', self.sim), patch.object(subprocess, 'run', self.run_tool):
            clock.monotonic.side_effect = lambda: self.now
            clock.sleep.side_effect = self.sleep
            brand.main()

    def test_waits_for_current_launch_then_retries_only_the_blank_frames(self):
        self.trace.write_text('{"done":true,"steps":[{"key":"previous"}]}')
        expected = {name + '.png': b'mark-' + name.encode() for name in brand.PAGES}
        self.frames = iter([b'blank', b'blank', *expected.values()])
        self.capture()
        self.assertEqual((self.compiled, self.verified), (1, 1))
        self.assertEqual(len(self.tokens), 16)
        self.assertEqual(len(set(self.tokens)), 16)
        self.assertEqual(len(self.shots), 18)
        self.assertEqual({p.name: p.read_bytes() for p in self.out.iterdir()}, expected)

    def test_timeout_includes_startup_and_preserves_only_the_last_failed_frame(self):
        self.frames = (f'blank-{i}'.encode() for i in range(100))
        with patch.object(brand, 'PAGE_TIMEOUT', 4.1), self.assertRaisesRegex(
                RuntimeError, 'welcome: timed out .*Missing or unexpected'):
            self.capture()
        self.assertAlmostEqual(self.now, 4.1)
        self.assertGreater(len(self.shots), 1)
        self.assertEqual(list(self.out.iterdir()), [self.out / 'welcome.last.png'])
        self.assertEqual((self.out / 'welcome.last.png').read_bytes(), self.shots[-1])
        self.assertEqual(self.verified, 0)

    def test_cold_launch_preserves_rendering_budget(self):
        self.launch_delay = brand.PAGE_TIMEOUT + 1
        self.capture()
        self.assertEqual(self.verified, 1)
        self.assertEqual(len(self.shots), len(brand.PAGES))

    def test_stale_trace_cannot_promote_an_old_screen(self):
        self.trace.write_text('{"done":true,"steps":[{"key":"previous"}]}')
        with patch.object(brand, 'PAGE_TIMEOUT', .5), self.assertRaisesRegex(
                RuntimeError, 'welcome: timed out .*launch'):
            self.capture()
        self.assertEqual(self.shots, [])
        self.assertFalse((self.out / 'welcome.png').exists())
        self.assertEqual((self.out / 'welcome.last.png').read_bytes(), b'old screen')

    def test_interrupted_screenshot_keeps_last_complete_frame(self):
        self.frames = iter([b'blank', b'partial'])
        with self.assertRaisesRegex(RuntimeError, 'welcome: .*screenshot.*timed out'):
            self.capture()
        self.assertEqual((self.out / 'welcome.last.png').read_bytes(), b'blank')

    def test_checker_error_is_not_retried_as_an_unrendered_page(self):
        self.frames = iter([b'mark', b'error'])
        with self.assertRaisesRegex(RuntimeError, 'update: CheckMark .*checker failed'):
            self.capture()
        self.assertEqual(self.shots, [b'mark', b'error'])
        self.assertFalse((self.out / 'update.png').exists())
        self.assertEqual(self.verified, 0)

    def test_requires_booted_simulator_and_preview_identity(self):
        with self.assertRaisesRegex(ValueError, 'booted simulator'):
            self.capture(device='unavailable')
        for key in self.info:
            with patch.dict(self.info, {key: 'different'}), self.assertRaisesRegex(ValueError, 'offline simulator'):
                self.capture()
        self.assertFalse(self.out.exists())
        self.assertEqual(self.compiled, 0)
