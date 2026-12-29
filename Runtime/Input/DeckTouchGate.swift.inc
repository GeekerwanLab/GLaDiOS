    // Keep the game view as the hit target for the hidden toolbar's
    // two-finger recovery recognizer even when the controller owns input.
    private var deckContacts = DeckTouchGate<ObjectIdentifier>()
    private var deckDownPoint: (Int32, Int32)?
    private let deckPointer = DeckPointerInput()
    private var deckPointerIDs: Set<ObjectIdentifier> = []
    private var deckViewportSize = CGSize.zero
    private var deckOutputOnTV: Bool?

    // A TV handoff can leave the local view and key window untouched.
    // A size notification for the same TV must keep a trackpad drag alive.
    private func deckSyncOutput() {
        let wasOnTV = deckOutputOnTV
        let external = onTV
        deckOutputOnTV = external
        if let wasOnTV, wasOnTV != external { deckInterrupted() }
    }

    private func deckTouchDown(_ x: Int32, _ y: Int32) {
        let first = deckDownPoint == nil
        deckDownPoint = (x, y)
        if first && DeckPointerWindows.shouldSendButton(F_LDOWN) { winios_post_touch_down(x, y) }
        else { winios_post_touch_move(x, y) }
    }
    private func deckTouchMove(_ x: Int32, _ y: Int32) {
        if deckDownPoint != nil { deckDownPoint = (x, y) }
        winios_post_touch_move(x, y)
    }
    private func deckTouchUp(_ x: Int32, _ y: Int32) {
        guard deckDownPoint != nil else { return }
        deckDownPoint = nil
        if DeckPointerWindows.shouldSendButton(F_LUP) { winios_post_touch_up(x, y) }
    }

    @objc private func deckInterrupted() { deckUpdatePadLock(true) }

    func deckUpdatePadLock(_ lock: Bool) {
        guard deckContacts.setLocked(lock) else { return }
        // A takeover must never resolve a tap, run a pending long press,
        // or send the remaining portion of a gesture after hiding the pad.
        deckPointerIDs.removeAll(keepingCapacity: true)
        deckPointer.cancel()
        touchGeneration &+= 1
        tmResetGesture()
        if let (x, y) = deckDownPoint { deckTouchUp(x, y) }
        if dragActive { postPointer(F_LUP) }
        dragActive = false
        dragTouch = nil
        panTouch = nil
        padGesture = false
        movedBeyondSlop = true
        twoFingerActive = false
        twoFingerMoved = false
        scrollAccum = 0
        relCarryX = 0
        relCarryY = 0
        tmgSwallowed.removeAll(keepingCapacity: true)
        BCDTouchExtras.cancelForPad()
    }

    private func deckPosition(_ p: CGPoint) -> (Int32, Int32) {
        let (x, y) = mapPoint(p)
        Self.cursor = CGPoint(x: Int(x), y: Int(y))
        if !desktopMode { HardwareInput.shared.noteTouchCursor(x: x, y: y, directProfile: true) }
        return (x, y)
    }

    private func deckSend(_ event: DeckPointerEvent) {
        switch event {
        case let .point(p):
            let (x, y) = deckPosition(p)
            if desktopMode { winios_pointer(x, y, F_MOVE | F_ABS, 0) }
            else { winios_post_touch_move(x, y) }
        case let .button(button, down, p):
            let (x, y) = deckPosition(p)
            let flags = (down ? F_LDOWN : F_LUP) << (button * 2)
            DeckPointerWindows.button(flags, x: x, y: y, absolute: true)
        case let .key(code, down): DeckPointerWindows.key(code, down)
        case let .wheel(notches, p):
            let (x, y) = deckPosition(p)
            winios_pointer(x, y, F_WHEEL | F_MOVE | F_ABS, UInt32(bitPattern: notches * 120))
        }
    }

    /// Decide once, before aim mode, legacy gestures or mouse emulation.
    /// Only direct fingers enter the selected profile. A Pencil, TV trackpad
    /// and the foldable's dedicated software trackpad keep their own routes.
    private func deckFilter(_ touches: Set<UITouch>, _ phase: UITouch.Phase, _ event: UIEvent?) -> Set<UITouch>? {
        deckSyncOutput()
        deckUpdatePadLock(TouchMouseGate.padOverlay)
        if deckContacts.locked && touches.allSatisfy({ $0.type == .direct || $0.type == .pencil }) { return nil }
        var allowed = touches.filter { touch in
            guard touch.type == .direct || touch.type == .pencil else { return true }
            let id = ObjectIdentifier(touch)
            switch phase {
            case .began:
                // A second finger must not turn an armed trackpad drag into
                // a scroll and consume the first finger's button release.
                if dragActive && touch.type == .direct { return false }
                return deckContacts.begin(id)
            case .ended, .cancelled: return deckContacts.finish(id)
            default: return deckContacts.accepted.contains(id)
            }
        }
        guard !allowed.isEmpty else { return nil }
        let profile = DeckPointerPreferences.shared.profile
        if phase == .began, profile.style != .standard, !onTV, !padGesture,
           (TouchMouseGate.override ?? TouchMouseGate.mode) != .off, !padBegins(allowed, event) {
            let direct = allowed.filter { $0.type == .direct }
            if !direct.isEmpty {
                let picture = gameRect()
                let suppressed = HardwareInput.shared.interceptTouches(direct, event, .began)
                for touch in direct {
                    let id = ObjectIdentifier(touch)
                    if suppressed || !picture.contains(touch.location(in: self)) {
                        allowed.remove(touch)
                        _ = deckContacts.finish(id)
                    } else { deckPointerIDs.insert(id) }
                }
            }
        }
        if !deckPointerIDs.isEmpty {
            let mine = allowed.filter { deckPointerIDs.contains(ObjectIdentifier($0)) }
            if !mine.isEmpty {
                allowed.subtract(mine)
                if phase == .ended || phase == .cancelled {
                    for touch in mine { deckPointerIDs.remove(ObjectIdentifier(touch)) }
                }
                if onTV || profile.style == .standard { deckPointer.cancel() }
                else {
                    deckPointer.receive(mine, phase: phase, in: self, map: profile.map,
                                        canContinue: { [weak self] in self?.onTV == false && !TouchMouseGate.padOverlay }) {
                        [weak self] in self?.deckSend($0)
                    }
                }
            }
        }
        return allowed.isEmpty ? nil : allowed
    }
