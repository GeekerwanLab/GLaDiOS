// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Host substitutes for unrelated controller, logging and keyboard UI services.
struct winios_gamepad {
    var buttons: UInt16 = 0
    var left_trigger: UInt8 = 0
    var right_trigger: UInt8 = 0
}
struct GamepadInput {
    static let shared = Self()
    func inputExtrasChanged() {}
}
struct LogStore {
    static let shared = Self()
    func log(_ message: String) {}
}
enum MetalBackedView {
    static func toggleKeyboard() { fatalError("Unexpected keyboard command") }
}

// Record at the Windows queue boundary, including repeat and cleanup posts.
@MainActor private var queue = [BCDTouchEvent]()
func winios_post_key(_ code: Int32, _ down: Int32) {
    MainActor.assumeIsolated { queue.append(.key(code, down: down != 0)) }
}
func winios_pointer(_ x: Int32, _ y: Int32, _ flags: UInt32, _ data: UInt32) {
    // Ignore absolute position when comparing edges.
    MainActor.assumeIsolated { queue.append(.mouse(flags & ~0x8001)) }
}

@main @MainActor enum TouchTurboCheck {
    static let settings = BCDTurboSettings(mouseLeft: true, mouseRight: true, keys: [0x41], rate: 10)

    static func main() {
        check(.mouse(BCDTouchEvent.leftDown), .mouse(BCDTouchEvent.leftUp))
        check(.mouse(BCDTouchEvent.rightDown), .mouse(BCDTouchEvent.rightUp))
        check(.key(0x41, down: true), .key(0x41, down: false))
        // CRPG Confirm and Cancel never repeat, even with mouse turbo enabled.
        // A gesture dropping an item cannot release a still-held shortcut.
        for down: UInt32 in [2, 8] {
            let up = down << 1
            DeckPointerWindows.assist(.mouse(down))
            BCDTurboLive.shared.advance(220)
            DeckPointerWindows.button(down, x: 32, y: 15, absolute: true)
            DeckPointerWindows.button(up, x: 32, y: 15, absolute: true)
            precondition(queue == [.mouse(down)])
            DeckPointerWindows.assist(.mouse(up))
            precondition(queue == [.mouse(down), .mouse(up)])
            queue.removeAll()
        }
        // A delayed Pencil or radial lift must not interrupt a new press.
        for down: UInt32 in [2, 8, 32] {
            let up = down << 1
            DeckPointerWindows.post(73, 29, 0x8000 | down, 0)
            DeckPointerWindows.button(down, layout: true)
            DeckPointerWindows.post(73, 29, 0x8000 | up, 0)
            precondition(queue == [.mouse(down)])
            DeckPointerWindows.button(up, layout: true)
            precondition(queue == [.mouse(down), .mouse(up)])
            queue.removeAll()
            DeckPointerWindows.button(down, x: 73, y: 29, absolute: true)
            DeckPointerWindows.post(0, 0, down, 0)
            DeckPointerWindows.post(0, 0, 0x800, 120)
            DeckPointerWindows.button(up, x: 73, y: 29, absolute: true)
            precondition(queue == [.mouse(down), .mouse(0x800)])
            DeckPointerWindows.post(0, 0, up, 0)
            precondition(queue == [.mouse(down), .mouse(0x800), .mouse(up)])
            queue.removeAll()
        }
        let keyboard = KeyboardAccessory()
        for code: Int32 in [0x10, 0x11, 0x12] {
            keyboard.toggle(code)
            DeckPointerWindows.assist(.key(code, down: true))
            DeckPointerWindows.key(code, true)
            DeckPointerWindows.key(code, false)
            DeckPointerWindows.assist(.key(code, down: false))
            precondition(queue == [.key(code, down: true)])
            keyboard.releaseModifiers()
            precondition(queue == [.key(code, down: true), .key(code, down: false)])
            queue.removeAll()
        }
        print("PASS turbo, CRPG shortcuts, keyboard latches and direct gestures share mouse and keyboard presses")
    }

    static func check(_ down: BCDTouchEvent, _ up: BCDTouchEvent) {
        let turbo = BCDTurboLive.shared
        turbo.configure(turbo: settings, macros: .init(), title: "Test")
        let sender = TouchSender()
        func gesture(_ event: BCDTouchEvent) {
            switch event {
            case .key(let key, let pressed): DeckPointerWindows.key(key, pressed)
            case .mouse(let flags): DeckPointerWindows.button(flags, x: 73, y: 29, absolute: true)
            default: fatalError("Unexpected gesture")
            }
        }
        func expect(_ phase: String, _ events: [BCDTouchEvent]) {
            guard queue == events else {
                print("FAIL \(phase) for \(down). Expected \(events), received \(queue)")
                exit(1)
            }
            queue.removeAll()
        }
        func verifyNextTap(_ phase: String) {
            gesture(down)
            gesture(up)
            expect(phase, [down, up])
        }

        // At 10 Hz the timer has already released the key after 60 ms.
        sender.send(down)
        turbo.advance(60)
        sender.send(up)
        expect("lift during up half", [down, up])
        verifyNextTap("after up half")

        // Two controls mapped to the same target share one repeat clock.
        sender.send(down)
        sender.send(down)
        sender.send(up)
        expect("first owner lifts", [down])
        turbo.advance(60)
        sender.send(down)
        sender.send(up)
        expect("second owner during up half", [up])
        turbo.advance(50)
        sender.send(up)
        expect("last owner lifts", [down, up])
        verifyNextTap("after duplicate binding")

        sender.send(down)
        turbo.releaseKeys()
        turbo.releaseKeys()
        expect("release all", [down, up])
        verifyNextTap("after interruption")

        // Neither a repeat nor an overdue control lift can release a gesture.
        gesture(down)
        sender.send(down)
        turbo.advance(60)
        turbo.advance(50)
        turbo.releaseKeys()
        sender.send(up)
        expect("gesture held across repeat and interruption", [down])
        gesture(up)
        expect("last gesture lifts", [up])
        verifyNextTap("after overlap")

        // An edit can keep turbo enabled while replacing a live target or rate.
        sender.send(down)
        var changed = settings
        changed.rate = 5
        turbo.configure(turbo: changed, macros: .init(), title: "Test")
        turbo.advance(150)
        turbo.advance(100)
        expect("change repeat settings", [down, up])
        verifyNextTap("after settings change")
    }
}
