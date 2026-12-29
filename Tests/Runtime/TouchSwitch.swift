// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Compile the restored touch state and the actual XInput/HID transport
// together. Stand in only for the Wine message queue at the last hop.
@_cdecl("NtUserPostMessage")
func post(_ window: UnsafeMutableRawPointer?, _ message: UInt32, _ w: UInt, _ l: Int) -> Int32 {
    precondition(UInt(bitPattern: window) == 0xffff && message == 0x219 && w == 7 && l == 0)
    return 1
}

@_cdecl("RtlGetLastWin32Error") func getError() -> UInt32 { 7 }
@_cdecl("RtlSetLastWin32Error") func setError(_ code: UInt32) { precondition(code == 7) }

@main enum TouchSwitchCheck {
    static func main() {
        for hid in [false, true] {
            var touch = TouchGamepadState()
            let control = UUID(), owner = UUID()
            var notifications = 0
            func publish(buttons: UInt16 = 0, changes: Int32 = 0) {
                let connected = touch.connected(to: 0, touchSlot: 0)
                if hid {
                    var state = winios_hidpad()
                    state.connected = connected ? 1 : 0
                    state.buttons = UInt32(touch.sample.buttons)
                    winios_hidpad_set_state(&state)
                    precondition(winios_hidpad_get_state(&state) == (connected ? 1 : 0))
                    precondition(state.buttons == UInt32(buttons))
                } else {
                    var state = winios_gamepad()
                    state.connected = connected ? 1 : 0
                    state.buttons = touch.sample.buttons
                    winios_gamepad_set_state(0, &state)
                    precondition(winios_gamepad_get_state(0, &state) == (connected ? 1 : 0))
                    precondition(state.buttons == buttons)
                }
                let sent = ideck_post_pad_change()
                precondition(sent == changes)
                notifications += Int(sent)
                precondition(ideck_post_pad_change() == 0)
            }
            touch.configure([], keepConnected: true)
            publish()
            touch.configure([control])
            publish(changes: 1)
            // Drain after every change so the pump cannot coalesce a hide
            // and a show. Exclude initial connection and final teardown.
            for keep in [false, true] {
                notifications = 0
                for _ in 0..<1000 {
                    touch.update(owner: owner, control: control, value: TouchPadAction.sample("A"))
                    publish(buttons: 0x1000)
                    touch.configure([], keepConnected: keep)
                    precondition(touch.connected == keep)
                    publish(changes: keep ? 0 : 1)
                    touch.configure([control], acceptingInput: false)
                    publish()
                    touch.configure([control])
                    precondition(touch.connected)
                    publish(changes: keep ? 0 : 1)
                }
                precondition(notifications == (keep ? 0 : 2000))
                print(hid ? "HID" : "XInput", "keep", keep, "WM_DEVICECHANGE", notifications)
            }
            touch.configure([], keepConnected: false)
            publish(changes: 1)
        }
        print("PASS 1000 round trips per policy on XInput and HID, neutral input and no spurious WM_DEVICECHANGE")
    }
}
