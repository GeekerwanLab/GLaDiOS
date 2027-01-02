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

    static func nudge(_ delta: CGPoint) {
        guard let dx = Int32(exactly: delta.x), let dy = Int32(exactly: delta.y) else { return }
        post(dx, dy, 1, 0)
    }

    // These direct clicks must stay at the previewed cursor. Do not send
    // them through a layout's turbo or its controller bindings.
    static func assist(_ event: BCDTouchEvent) {
        switch event {
        case .key(let code, let down): key(code, down)
        case .mouse(let flags): button(flags)
        default: break
        }
    }

    static func key(_ code: Int32, _ down: Bool, layout: Bool = false) {
        if layout && !controls.edge(code, down: down) { return }
        if held.edge(code, down: down) { winios_post_key(code, down ? 1 : 0) }
    }

    // The three mouse pairs are 2/4, 8/16 and 32/64. Direct Windows
    // touches still use their original queue functions to update the cursor.
    static func shouldSendButton(_ flags: UInt32, layout: Bool = false) -> Bool {
        let down = flags & 0x2A != 0
        let code = -Int32(down ? flags : flags >> 1)
        if layout && !controls.edge(code, down: down) { return false }
        return held.edge(code, down: down)
    }

    // Trackpad, Pencil and gesture actions post one button at a time,
    // optionally with position flags. Motion and scrolling pass through.
    static func post(_ x: Int32, _ y: Int32, _ flags: UInt32, _ data: UInt32, layout: Bool = false) {
        let edge = flags & 0x7E
        guard edge == 0 || shouldSendButton(edge, layout: layout) else { return }
        winios_pointer(x, y, flags, data)
    }

    static func button(_ flags: UInt32, x: Int32 = 0, y: Int32 = 0, absolute: Bool = false, layout: Bool = false) {
        let position: UInt32 = absolute ? (flags & 0x2A != 0 ? 0x8001 : 0x8000) : 0
        post(x, y, flags | position, 0, layout: layout)
    }
}
