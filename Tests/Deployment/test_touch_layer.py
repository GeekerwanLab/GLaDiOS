# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check both entry points to the shared touch layer generator."""
from pathlib import Path
import sys
import unittest

from Tools.Build import touch_controls

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tools/MacLab"))
import controls


SOURCE = """@MainActor protocol BCDTouchInput: AnyObject {
    func send(_ event: BCDTouchEvent)
}
@MainActor protocol BCDTouchArranging: AnyObject {}
struct Layer: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            if editing, let arranging { Color.clear.gesture(emptySpaceSelection) }
        }
    }
}
"""


class TouchLayerTests(unittest.TestCase):
    def test_app_and_mac_lab_generate_the_same_checked_layer(self):
        app = touch_controls.layer(SOURCE)
        for name in ("BCDTouchInput", "BCDTouchArranging"):
            self.assertIn(f"@MainActor protocol {name}: AnyObject, Sendable {{", app)
        self.assertIn("if editing, arranging != nil { Color.clear.gesture(emptySpaceSelection) }", app)
        mac = controls.extract("BCDTouchControls", SOURCE + controls.SECTIONS["BCDTouchControls"][1])
        self.assertEqual(mac.split("\n", 1)[1], app)

    def test_preserves_gesture_bindings_and_adapter_identity(self):
        other = """func select() {
    if editing, let arranging { arranging.select(nil) }
}
nonisolated static func == (a: Self, b: Self) -> Bool {
    a.input === b.input && a.arranging === b.arranging
}
"""
        app = touch_controls.layer(SOURCE + other)
        self.assertIn(other, app)
        mac = controls.extract("BCDTouchControls", SOURCE + other + controls.SECTIONS["BCDTouchControls"][1])
        self.assertEqual(mac.split("\n", 1)[1], app)

    def test_unexpected_protocols_and_edit_condition_fail_closed(self):
        for marker in ("BCDTouchInput", "BCDTouchArranging", "let arranging"):
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                touch_controls.layer(SOURCE.replace(marker, "unexpected"))
        with self.assertRaises(ValueError):
            touch_controls.layer(SOURCE + "@MainActor protocol BCDTouchInput: AnyObject, Sendable {}")
