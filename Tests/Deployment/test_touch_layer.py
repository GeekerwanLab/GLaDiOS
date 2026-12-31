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


SOURCE = """    private weak var input: BCDTouchInput?
    self?.input?.send(event)
        guard finger == nil, let touch = touches.first else { return }
        guard let finger, let touch = touches.first(where: { ObjectIdentifier($0) == finger }) else { return }
@MainActor protocol BCDTouchInput: AnyObject {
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
for g in s.gestureRecognizers ?? [] {
    g.delaysTouchesBegan = false
    g.cancelsTouchesInView = false
}
case .text(let words): text(words, box: size.height * 1.05)
case "LB", "RB", "LT", "RT": text(name, box: size.height * 1.05)
Text(BCDTouchNames.padLabel(name)).foregroundStyle(Color.white.opacity(0.95 * opacity))
"""


class TouchLayerTests(unittest.TestCase):
    def test_app_and_mac_lab_generate_the_same_checked_layer(self):
        app = touch_controls.layer(SOURCE)
        for name in ("BCDTouchInput", "BCDTouchArranging"):
            self.assertIn(f"@MainActor protocol {name}: AnyObject, Sendable {{", app)
        self.assertIn("if editing, arranging != nil { Color.clear.gesture(emptySpaceSelection) }", app)
        self.assertIn("down ? paint.pressedLabel : DeckInk.shell", app)
        self.assertIn("where !g.deckReservesMenuTouches", app)
        mac = controls.extract("BCDTouchControls", SOURCE + controls.SECTIONS["BCDTouchControls"][1])
        self.assertEqual(mac.split("\n", 1)[1], app)

    def test_racing_pedals_size_both_labels_to_the_short_edge(self):
        app = touch_controls.layer(SOURCE)
        self.assertIn("text(words, box: box * 1.05)", app)
        self.assertIn("text(name, box: box * 1.05)", app)
        with self.assertRaisesRegex(ValueError, "trigger labels"):
            touch_controls.layer(SOURCE.replace("box: size.height * 1.05", "unexpected", 1))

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
        for marker in ("BCDTouchInput", "BCDTouchArranging", "let arranging", "Color.white", "s.gestureRecognizers"):
            with self.subTest(marker=marker), self.assertRaises(ValueError):
                touch_controls.layer(SOURCE.replace(marker, "unexpected"))
        with self.assertRaises(ValueError):
            touch_controls.layer(SOURCE + "@MainActor protocol BCDTouchInput: AnyObject, Sendable {}")

    def test_key_view_rechecks_its_input_lifetime(self):
        app = touch_controls.layer(SOURCE)
        self.assertIn("var deckInputGeneration: Int { get }", app)
        self.assertIn("self?.deckPressInput?.send(event)", app)
        self.assertIn("guard deckPressInput != nil", app)
        self.assertLess(app.index("finish()"), app.index("guard finger == nil"))
        for token in ("private weak var input", "self?.input?", "guard finger", "guard let finger"):
            with self.subTest(token=token), self.assertRaises(ValueError):
                touch_controls.layer(SOURCE.replace(token, "unexpected"))

    def test_pressed_label_and_rim_use_the_same_ink_on_both_targets(self):
        rule = "case .glow, .solid: return onLight ? Color(red: 0.1, green: 0.1, blue: 0.14) : Color.white\n"
        layer = touch_controls.paint(rule * 2)
        self.assertEqual(layer.count("BCDStyle.onAccent"), 2)
        mac = controls.extract("BCDTouchLookViews", rule * 2 + controls.SECTIONS["BCDTouchLookViews"][1])
        self.assertEqual(mac.split("\n", 1)[1], layer)
        with self.assertRaises(ValueError):
            touch_controls.paint(rule)
