// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// The GeekerwanLab notice and permission apply to its original contributions.
// Mapping adapted from BCD GamepadInput.swift. See THIRD-PARTY-NOTICES.md
// for Russell Barton's controller work in thebcd69/bcd-games #46.
#if !IDECK_PREVIEW || DECK_MAC_PREVIEW
import GameController

extension GamepadSample {
    /// Both hosts use the same button layout and signed stick range. Leave
    /// dead zones to Windows games. The Mac mouse applies its own in DeckTouch.
    static func physical(_ pad: GCExtendedGamepad) -> Self {
        func trigger(_ raw: Float) -> UInt8 {
            guard raw.isFinite else { return 0 }
            return UInt8((max(0, min(1, raw)) * 255).rounded())
        }
        var result = Self()
        if pad.dpad.up.isPressed { result.buttons |= 0x0001 }
        if pad.dpad.down.isPressed { result.buttons |= 0x0002 }
        if pad.dpad.left.isPressed { result.buttons |= 0x0004 }
        if pad.dpad.right.isPressed { result.buttons |= 0x0008 }
        if pad.buttonMenu.isPressed { result.buttons |= 0x0010 }
        if pad.buttonOptions?.isPressed == true { result.buttons |= 0x0020 }
        if pad.leftThumbstickButton?.isPressed == true { result.buttons |= 0x0040 }
        if pad.rightThumbstickButton?.isPressed == true { result.buttons |= 0x0080 }
        if pad.leftShoulder.isPressed { result.buttons |= 0x0100 }
        if pad.rightShoulder.isPressed { result.buttons |= 0x0200 }
        if pad.buttonHome?.isPressed == true { result.buttons |= 0x0400 }
        if pad.buttonA.isPressed { result.buttons |= 0x1000 }
        if pad.buttonB.isPressed { result.buttons |= 0x2000 }
        if pad.buttonX.isPressed { result.buttons |= 0x4000 }
        if pad.buttonY.isPressed { result.buttons |= 0x8000 }
        result.lt = trigger(pad.leftTrigger.value)
        result.rt = trigger(pad.rightTrigger.value)
        result.lx = axis(Double(pad.leftThumbstick.xAxis.value))
        result.ly = axis(Double(pad.leftThumbstick.yAxis.value))
        result.rx = axis(Double(pad.rightThumbstick.xAxis.value))
        result.ry = axis(Double(pad.rightThumbstick.yAxis.value))
        return result
    }
}
#endif
