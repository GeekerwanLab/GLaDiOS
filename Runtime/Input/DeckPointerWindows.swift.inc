// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Both the virtual keyboard and direct gestures can own e.g. Shift or WASD.
// Physical keyboards, pointers and XInput keep their existing paths.
@MainActor enum DeckPointerWindows {
    private static var held = DeckPointerHolds()
    // A turbo timer can release its key on suspension, before UIKit
    // delivers the control's lift. That lift must not release a gesture
    // or a keyboard latch which is still holding the same key.
    private static var controls = DeckPointerHolds()

    static func key(_ code: Int32, _ down: Bool, layout: Bool = false) {
        if layout && !controls.edge(code, down: down) { return }
        if held.edge(code, down: down) { winios_post_key(code, down ? 1 : 0) }
    }

    static func button(_ flags: UInt32, x: Int32 = 0, y: Int32 = 0, absolute: Bool = false, layout: Bool = false) {
        // The three mouse pairs are 2/4, 8/16 and 32/64.
        let down = flags & 0x2A != 0
        let code = -Int32(down ? flags : flags >> 1)
        if layout && !controls.edge(code, down: down) { return }
        guard held.edge(code, down: down) else { return }
        let position: UInt32 = absolute ? (down ? 0x8001 : 0x8000) : 0
        winios_pointer(x, y, flags | position, 0)
    }
}
