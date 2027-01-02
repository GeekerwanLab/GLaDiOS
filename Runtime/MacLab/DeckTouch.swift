// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import GameController

/// One writable Apple profile per game, independent of the hardware roster.
/// The guest can enumerate off the main thread. Publish the profile before
/// entering the guest, and only mutate its controls from the focused surface.
@objc(DeckMacGamepad) final class DeckMacGamepad: NSObject {
    private static let lock = NSLock()
    private static var published: GCExtendedGamepad?
    private static var requested = false
    private static var gcClaimed = false
    private static var hidRequested = false
    private static var hidState = GamepadSample()
    private static var hidObserver: ((Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void)?

    @objc static var guestProfile: GCExtendedGamepad? {
        lock.withLock {
            requested = published != nil
            return published
        }
    }

    @objc static var hidConnected: Bool {
        lock.withLock { published != nil && !gcClaimed }
    }

    @objc static func claimGameController() {
        let observer: ((Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void)? = lock.withLock {
            guard !gcClaimed else { return nil }
            gcClaimed = true
            return published != nil ? hidObserver : nil
        }
        observer?(false, 0, 0, 0, 0, 0, 0, 0)
    }

    @objc static func markHIDRequested() {
        lock.withLock {
            if published != nil && !gcClaimed { hidRequested = true }
        }
    }

    @objc static func setHIDObserver(_ observer: ((Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void)?) {
        lock.withLock { hidObserver = observer }
    }

    @objc static func readHIDState(_ handler: (Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void) {
        let snapshot = lock.withLock { (published != nil && !gcClaimed, hidState) }
        let s = snapshot.1
        handler(snapshot.0, s.buttons, s.lx, s.ly, s.rx, s.ry, s.lt, s.rt)
    }

    // Like DeckServiceFirstPress for keyboard and mouse, report only a
    // delivered press on a profile the game has actually requested.
    @MainActor var firstPress: (() -> Void)?

    // Individual setters only notify the element's observers. Stage one
    // frame, then copy it through GameController so both element and
    // profile handlers receive the same input without synthetic callbacks.
    private let staging = GCController.withExtendedGamepad()
    private let device = GCController.withExtendedGamepad()
    private var last = GamepadSample()
    private weak var owner: DeckTouch?

    @MainActor static func prepare(enabled: Bool) -> DeckMacGamepad? {
        let pad = enabled ? DeckMacGamepad() : nil
        let profile = pad?.device.extendedGamepad
        let observer: ((Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void)? = lock.withLock {
            published = profile
            requested = false
            gcClaimed = false
            hidRequested = false
            hidState = GamepadSample()
            return hidObserver
        }
        observer?(profile != nil, 0, 0, 0, 0, 0, 0, 0)
        return pad
    }

    @MainActor func update(_ state: GamepadSample, from input: DeckTouch) {
        if input.target?.window?.isKeyWindow == true { owner = input }
        // Hiding a window can cancel UIKit touches after the game returned.
        // Do not publish those late releases to a retired guest.
        guard owner === input, state != last, let pad = staging.extendedGamepad,
              let output = device.extendedGamepad else { return }
        let snapshot: (gcReq: Bool, hidReq: Bool, claimed: Bool,
                       observer: ((Bool, UInt16, Int16, Int16, Int16, Int16, UInt8, UInt8) -> Void)?)? = Self.lock.withLock {
            guard Self.published === output else { return nil }
            Self.hidState = state
            return (Self.requested, Self.hidRequested, Self.gcClaimed, Self.hidObserver)
        }
        guard let snapshot else { return }
        let old = last
        last = state
        let changed = state.buttons ^ old.buttons
        func button(_ mask: UInt16, _ element: GCControllerButtonInput?) {
            if changed & mask != 0 { element?.setValue(state.buttons & mask != 0 ? 1 : 0) }
        }
        button(0x1000, pad.buttonA)
        button(0x2000, pad.buttonB)
        button(0x4000, pad.buttonX)
        button(0x8000, pad.buttonY)
        button(0x0100, pad.leftShoulder)
        button(0x0200, pad.rightShoulder)
        button(0x0040, pad.leftThumbstickButton)
        button(0x0080, pad.rightThumbstickButton)
        button(0x0010, pad.buttonMenu)
        button(0x0020, pad.buttonOptions)
        button(0x0400, pad.buttonHome)
        if changed & 15 != 0 {
            func bit(_ mask: UInt16) -> Float { state.buttons & mask != 0 ? 1 : 0 }
            pad.dpad.setValueForXAxis(bit(8) - bit(4), yAxis: bit(1) - bit(2))
        }
        if state.lt != old.lt { pad.leftTrigger.setValue(Float(state.lt) / 255) }
        if state.rt != old.rt { pad.rightTrigger.setValue(Float(state.rt) / 255) }
        func axis(_ value: Int16) -> Float { Float(value) / (value < 0 ? 32768 : 32767) }
        if state.lx != old.lx || state.ly != old.ly {
            pad.leftThumbstick.setValueForXAxis(axis(state.lx), yAxis: axis(state.ly))
        }
        if state.rx != old.rx || state.ry != old.ry {
            pad.rightThumbstick.setValueForXAxis(axis(state.rx), yAxis: axis(state.ry))
        }
        output.setStateFrom(pad)
        if !snapshot.claimed {
            snapshot.observer?(true, state.buttons, state.lx, state.ly, state.rx, state.ry, state.lt, state.rt)
        }
        if (snapshot.gcReq || snapshot.hidReq), changed & state.buttons != 0, input.target?.window?.isKeyWindow == true,
           let notify = firstPress {
            firstPress = nil
            notify()
        }
    }
}

/// The regular GLaDiOS touch layer owns all hit shapes, haptics, multitouch
/// and gestures. Only its output changes for a Mac game.
@MainActor final class DeckTouch: NSObject, BCDTouchInput {
    var deckInputGeneration: Int { resetGeneration }
    weak var target: (UIView & DeckInputTarget)?
    weak var keyboard: DeckKeyboard?
    var gamepad: DeckMacGamepad?
    private var pad = TouchGamepadState()
    private var external: GCExtendedGamepad?
    private var physical = GamepadSample()
    private var waitingForRelease = false
    var mappingPaused = false {
        didSet {
            guard mappingPaused != oldValue else { return }
            target?.setMousePaused?(mappingPaused)
            if mappingPaused { releaseButtons() }
            waitingForRelease = external != nil
            updateOwnership(force: true)
            readExternal()
        }
    }
    private(set) var hasController = false
    let pointer = DeckPointerInput()
    private var prompt = false
    private(set) var acceptsPromptTap = false

    // A desktop-client error can present its own mouse-only button. Let a
    // finger reach it only in free space while the pad is completely idle.
    func servicePrompt(_ active: Bool) {
        if active && !prompt { pointer.cancel() }
        prompt = active
        updateOwnership()
    }

    func direct(_ touches: Set<UITouch>, phase: UITouch.Phase, in surface: UIView, map: DeckPointerMap) {
        guard !mappingPaused, !hasController, !prompt, target?.window?.isKeyWindow == true else { pointer.cancel(); return }
        let direct = touches.filter { $0.type == .direct }
        guard !direct.isEmpty else { return }
        // Unity's UI may need a hover frame before a fresh mouse down.
        // Position the pointer on contact, while the tap is still pending.
        let hover = phase == .began && !pointer.active && DeckMacSession.separatesTouchHover &&
            direct.count == 1 && map[.tap].button != nil
        pointer.receive(direct, phase: phase, in: surface, map: map,
                        canContinue: { [weak self] in self?.target?.canPoint() == true }) { [weak self, weak surface] event in
            guard let self, let surface else { return }
            self.sendPointer(event, from: surface)
        }
        if hover, pointer.active, let finger = direct.first {
            sendPointer(.point(finger.location(in: surface)), from: surface)
        }
    }

    // Keep UIKit points for gesture thresholds. The guest view's transform
    // accounts for scaling and letterboxing exactly once, at the boundary.
    func sendPointer(_ event: DeckPointerEvent, from surface: UIView) {
        guard let target else { return }
        // The guest can close its window during the initial hover.
        let generation = resetGeneration
        switch event {
        case let .point(p): target.point(at: surface.convert(p, to: target))
        case let .button(index, down, p):
            if down { target.point(at: surface.convert(p, to: target)) }
            guard generation == resetGeneration else { return }
            press(.mouse(index), down)
        case let .key(code, down):
            if let binding = DeckMacButton.layout(code) { press(binding, down) }
        case let .wheel(ticks, p):
            target.point(at: surface.convert(p, to: target))
            guard generation == resetGeneration else { return }
            target.scroll(CGPoint(x: 0, y: Int(ticks)))
        }
    }

    // Use the resting thresholds solely for input ownership. Preserve
    // small stick deflections and trigger values in the Xbox profile.
    private func atRest(_ sample: GamepadSample) -> Bool {
        sample.buttons == 0 && sample.lt <= 30 && sample.rt <= 30 &&
            hypot(Double(sample.lx), Double(sample.ly)) <= 7849 &&
            hypot(Double(sample.rx), Double(sample.ry)) <= 8689
    }

    private func updateOwnership(force: Bool = false) {
        let direct = !mappingPaused && prompt && hasController && !pad.hasActiveTouches && latch.isEmpty && vector == .zero &&
            (gamepad == nil || atRest(physical))
        guard force || direct != acceptsPromptTap else { return }
        acceptsPromptTap = direct
        target?.setControllerActive(mappingPaused || (hasController && !direct))
    }

    private var held: Set<DeckMacButton> = []
    private var latch: [DeckMacButton: Int] = [:]
    private(set) var resetGeneration = 0
    private var link: CADisplayLink?
    private var escapeRelease: Timer?
    private var vector = CGPoint.zero

    func padSurface(control: UUID, name: String, changed: @escaping (CGSize, Bool) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed))
    }

    func padSurface(control: UUID, name: String, latches: Bool,
                    changed: @escaping (CGSize, Bool) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed, latches: latches))
    }

    func floatingPadSurface(control: UUID, name: String, diameter: CGFloat, follow: Bool,
                            changed: @escaping (CGSize, Bool) -> Void, landed: @escaping (CGSize?) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed,
                                floatDiameter: diameter, floatFollow: follow, landed: landed))
    }

    func nudge(_ delta: CGPoint) {
        guard !mappingPaused, !hasController, !prompt,
              let target, target.window?.isKeyWindow == true, target.canPoint() else { return }
        target.move(delta)
    }

    /// Only the CRPG strip translates Reveal. Option in a player's
    /// keyboard layout or custom gesture must remain Option.
    func sendShortcut(_ event: BCDTouchEvent, commandForLabels: Bool) {
        if commandForLabels, case .key(0x12, let down) = event {
            if !mappingPaused { press(.modifier(0xE3), down) }
        } else { send(event) }
    }

    func send(_ event: BCDTouchEvent) {
        guard !mappingPaused else { return }
        switch event {
        case .toggleKeyboard: keyboard?.toggle()
        case let .wheel(amount): target?.scroll(CGPoint(x: 0, y: CGFloat(amount) / 120))
        case let .key(vk, down):
            if let binding = DeckMacButton.layout(vk) { press(binding, down) }
        case let .mouse(flags):
            for (index, bits) in [(BCDTouchEvent.leftDown, BCDTouchEvent.leftUp),
                                  (BCDTouchEvent.rightDown, BCDTouchEvent.rightUp),
                                  (BCDTouchEvent.middleDown, BCDTouchEvent.middleUp)].enumerated() {
                if flags & bits.0 != 0 { press(.mouse(UInt32(index)), true) }
                if flags & bits.1 != 0 { press(.mouse(UInt32(index)), false) }
            }
        }
    }

    func configure(_ items: [BCDTouchItem], wheel: UUID? = nil) {
        // Initial layout, rotation and hiding the touch layer can all happen
        // mid-press. Release only the controls owned by the old layout.
        resetButtons(deliver: true, keepingPhysical: true)
        hasController = wheel != nil || items.contains { $0.action.isPad }
        pad.configure(wheel.map { [$0] } ?? Set(items.map(\.id)))
        updateOwnership(force: true)
    }

    func touch(owner: UUID, control: UUID, value: GamepadSample?) {
        guard !mappingPaused, target?.window?.isKeyWindow == true || value == nil else { return }
        pad.update(owner: owner, control: control, value: value)
        if prompt { updateOwnership() }
        applyPad()
    }

    // Both isolated input routes share the pointer's display link
    // without taking over GameController callbacks or creating a touch owner.
    func follow(_ profile: GCExtendedGamepad?) {
        guard profile !== external else { return }
        external = profile
        waitingForRelease = false
        readExternal()
        updateLink()
    }

    private func readExternal() {
        var next = GamepadSample()
        if let external, !mappingPaused, keyboard?.isFirstResponder != true {
            next = .physical(external)
            #if !IDECK_MAC_LAB
            // The menu chord must not also send Tab and Escape.
            if next.buttons & 0x30 == 0x30 { waitingForRelease = true }
            #endif
            if gamepad == nil {
                // Only desktop mapping turns the left stick into four keys
                // and applies a pointer response curve to the right stick.
                if next.lt <= 30 { next.lt = 0 }
                if next.rt <= 30 { next.rt = 0 }
                if BCDTouchRules.direction(dx: Double(next.lx), dy: -Double(next.ly), diameter: 65_536) < 0 {
                    next.lx = 0
                    next.ly = 0
                }
                let length = hypot(Double(next.rx), Double(next.ry))
                let scale = length <= 8689 ? 0 : min(1, (length - 8689) / (32767 - 8689)) / length
                next.rx = GamepadSample.axis(Double(next.rx) * scale)
                next.ry = GamepadSample.axis(Double(next.ry) * scale)
            }
            if waitingForRelease {
                if gamepad == nil ? next == GamepadSample() : atRest(next) { waitingForRelease = false }
                next = GamepadSample()
            }
        }
        guard next != physical else { return }
        physical = next
        applyPad()
    }

    private func applyPad() {
        let sample = GamepadSample.merge(physical: physical, touch: pad.sample)
        if let gamepad {
            gamepad.update(sample, from: self)
            // Reset may also have left an explicit key or mouse button to
            // release. Never synthesize any desktop action from this pad.
            if !held.isEmpty { applyDesktop(GamepadSample()) }
            if prompt { updateOwnership() }
            return
        }
        applyDesktop(sample)
    }

    private func applyDesktop(_ sample: GamepadSample) {
        var keys = Set(TouchPadAction.buttons.compactMap { (name, bit) in
            sample.buttons & bit == 0 ? nil : DeckMacButton.pad(name)
        })
        if sample.lt > 0 { keys.insert(.mouse(1)) }
        if sample.rt > 0 { keys.insert(.mouse(0)) }
        let direction = BCDTouchRules.direction(dx: Double(sample.lx), dy: -Double(sample.ly), diameter: 65_536)
        keys.formUnion(BCDTouchRules.held(direction, BCDKeyStick.wasd.keys).compactMap(DeckMacButton.layout))
        // A guest can close its window synchronously inside a key event.
        // Do not dispatch the rest of this frame or restart its pointer.
        let generation = resetGeneration
        // Keep modifier flags on key-up and mouse-up when a switch
        // interrupts a shortcut. Physical controls can still own those keys.
        let released = held.subtracting(keys)
        for old in released {
            if case .modifier = old { continue }
            press(old, false)
            guard generation == resetGeneration else { return }
        }
        for old in released {
            if case .modifier = old {
                press(old, false)
                guard generation == resetGeneration else { return }
            }
        }
        for new in keys.subtracting(held) {
            press(new, true)
            guard generation == resetGeneration else { return }
        }
        held = keys
        let x = CGFloat(sample.rx) / 32768, y = -CGFloat(sample.ry) / 32768
        // The shared touch surface already applies the configured radial
        // dead zone. A second 15% cutoff used to swallow small corrections.
        vector = CGPoint(x: x, y: y)
        if prompt { updateOwnership() }
        updateLink()
    }

    private func updateLink() {
        if vector == .zero && external == nil {
            link?.invalidate()
            link = nil
        } else if link == nil {
            let timer = CADisplayLink(target: self, selector: #selector(aim))
            timer.add(to: .main, forMode: .common)
            link = timer
        }
    }

    @objc private func aim(_ timer: CADisplayLink) {
        guard let target, target.window?.isKeyWindow == true else {
            interrupt()
            return
        }
        if external != nil { readExternal() }
        guard vector != .zero else { return }
        let dt = max(0, min(0.05, timer.targetTimestamp - timer.timestamp))
        let step = target.bounds.width * dt * 0.8
        target.move(CGPoint(x: vector.x * step, y: vector.y * step))
    }

    // A toolbar Button fires only on release. A down/up pair in the same
    // run-loop turn disappears in games that poll key state once per frame.
    func tapEscape() {
        guard escapeRelease == nil, target?.window?.isKeyWindow == true,
              let key = DeckMacButton.layout(0x1B) else { return }
        press(key, true)
        let timer = Timer(timeInterval: 0.08, target: self, selector: #selector(endEscape(_:)),
                          userInfo: nil, repeats: false)
        escapeRelease = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func endEscape(_ timer: Timer) {
        guard timer === escapeRelease else { return }
        escapeRelease = nil
        if let key = DeckMacButton.layout(0x1B) { press(key, false) }
    }

    // A second finger or a second control can hold the same key. Deliver
    // just the first down and last up, including on cancellation.
    private func press(_ button: DeckMacButton, _ down: Bool) {
        let old = latch[button] ?? 0
        guard down ? target?.window?.isKeyWindow == true : old > 0 else { return }
        let count = old + (down ? 1 : -1)
        latch[button] = count > 0 ? count : nil
        if prompt && down { updateOwnership() }
        if old == 0 || count == 0 { dispatch(button, down) }
        if prompt && !down { updateOwnership() }
    }

    private func dispatch(_ button: DeckMacButton, _ down: Bool) {
        switch button {
        case let .key(code, text): target?.touchKey(code, characters: text, pressed: down)
        case let .modifier(hid): target?.touchModifier(hid, pressed: down)
        case let .mouse(index): target?.touchButton(index, pressed: down)
        }
    }

    @objc func releaseButtons() {
        resetButtons(deliver: true)
    }

    func interrupt() {
        external = nil
        releaseButtons()
    }

    // The guest can destroy its input system while a button is down.
    // Balance our own state without dispatching key-up into a closed window.
    func discardButtons() {
        external = nil
        resetButtons(deliver: false)
    }

    private func resetButtons(deliver: Bool, keepingPhysical: Bool = false) {
        resetGeneration &+= 1
        // The latch below reconciles gesture, pad and toolbar holds once.
        pointer.cancel(deliver: false)
        escapeRelease?.invalidate()
        escapeRelease = nil
        pad.clear()
        if !keepingPhysical { physical = GamepadSample() }
        if deliver {
            // Reconcile once with the remaining physical state. All touch,
            // toolbar and direct-key owners have just left together.
            held = Set(latch.keys)
            latch = latch.mapValues { _ in 1 }
            applyPad()
            if gamepad != nil { updateLink() }
        } else {
            latch.removeAll()
            held.removeAll()
            vector = .zero
            updateLink()
        }
    }
}

@MainActor final class DeckKeyboard: UIView, UIKeyInput {
    weak var target: (UIView & DeckInputTarget)?
    override var canBecomeFirstResponder: Bool { true }
    var hasText: Bool { true }
    var autocorrectionType = UITextAutocorrectionType.no
    var autocapitalizationType = UITextAutocapitalizationType.none

    func toggle() {
        if isFirstResponder {
            resignFirstResponder()
            target?.becomeFirstResponder()
        } else {
            becomeFirstResponder()
        }
    }
    func insertText(_ text: String) {
        guard window?.isKeyWindow == true else { return }
        target?.touchInsertText(text)
    }
    func deleteBackward() {
        guard window?.isKeyWindow == true else { return }
        target?.touchKey(51, characters: "\u{7f}", pressed: true)
        target?.touchKey(51, characters: "\u{7f}", pressed: false)
    }
}
