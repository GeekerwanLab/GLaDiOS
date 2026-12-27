# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check simulator frame geometry on the Mac without a simulator or OCR model."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOLS = ROOT / 'Tools/Localization'
SWIFTC = ['xcrun', 'swiftc', '-O', '-j', '1', '-num-threads', '1']


@unittest.skipUnless(sys.platform == 'darwin', 'requires the macOS SDK and sips')
class SimulatorFrameTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.root = Path(tmp.name)

        def render(source, name, *args):
            subprocess.run(['sips', *args, source, '--out', name], cwd=cls.root,
                           stdout=subprocess.DEVNULL, check=True)

        # The only contrasting pixels are a 128px mark inset 40px from the top left.
        render(ROOT / 'Docs/gladios.png', 'mark.png', '-z', '128', '128')
        render('mark.png', 'canvas.png', '-p', '1280', '1280')
        crop = ('--cropOffset', '536', '536', '-c')
        render('canvas.png', 'portrait.png', *crop, '640', '400')
        render('canvas.png', 'landscape.png', *crop, '400', '640')
        render('portrait.png', 'left.png', '-r', '-90')
        render('landscape.png', 'right.png', '-r', '90')
        render('portrait.png', 'wrong-turn.png', '-r', '90')
        # Zero offsets mean a centered crop in sips. Use only the empty padding.
        render('canvas.png', 'blank.png', '--cropOffset', '1', '1', '-c', '400', '640')
        # A different shell with the original amber eye count must still fail.
        render('canvas.png', 'mirror.png', '-f', 'horizontal')
        render('mirror.png', 'wrong-mark.png', *crop, '640', '400')
        render('wrong-mark.png', 'wrong-left.png', '-r', '-90')

    def test_wizard_checks_upright_then_sideways_portrait_only(self):
        checker = self.root / 'CheckMark'
        subprocess.run([*SWIFTC, TOOLS / 'CheckMark.swift', '-o', checker], check=True)
        shots = self.root / 'shots'
        shots.mkdir()
        valid = ('portrait', 'landscape', 'left')
        for name in (*valid, 'right', 'wrong-turn', 'blank', 'wrong-mark', 'wrong-left'):
            with self.subTest(name=name):
                (shots / 'frame.png').write_bytes((self.root / (name + '.png')).read_bytes())
                result = subprocess.run([checker, self.root / 'mark.png', shots], capture_output=True, text=True)
                expected = 0 if name in valid else 1
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                if expected:
                    self.assertIn('Missing or unexpected GLaDiOS mark', result.stdout)

    def test_vision_orientation_and_contrast_use_the_same_rectangle(self):
        # Run a known Vision box through the sampler before the script starts OCR.
        harness = self.root / 'Geometry.swift'
        harness.write_text("""
let cases: [(String, Int, Int, CGImagePropertyOrientation)] = [
    ("portrait", 400, 640, .up), ("landscape", 640, 400, .up),
    ("left", 400, 640, .right), ("right", 640, 400, .left)
]
for (name, width, height, expected) in cases {
    let url = URL(fileURLWithPath: name + ".png")
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let trace = Trace(viewport: [0, 0, width, height], done: true)
    let orientation = trace.orientation(for: image)
    precondition(orientation == expected, name)
    let w = CGFloat(width), h = CGFloat(height)
    let box = CGRect(x: 40/w, y: 1-168/h, width: 128/w, height: 128/h)
    precondition(sampledContrast(box, in: image, orientation: orientation) > 4.5, name)
    let blank = box.offsetBy(dx: 200/w, dy: 0)
    precondition(sampledContrast(blank, in: image, orientation: orientation) < 4.5, name)
}
if CommandLine.arguments.count == 1 { exit(0) }
""" + (TOOLS / 'ScreenText.swift').read_text())
        test = self.root / 'Geometry'
        subprocess.run([*SWIFTC, harness, '-o', test], check=True)
        subprocess.run([test], cwd=self.root, check=True)
