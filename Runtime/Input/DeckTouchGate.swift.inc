    // These methods belong to MetalBackedView. Keep the game view as the
    // hit target for the hidden toolbar's two-finger recovery recognizer.
    private var deckContacts = DeckTouchGate<ObjectIdentifier>()
    private var deckDownPoint: (Int32, Int32)?

    private func deckTouchDown(_ x: Int32, _ y: Int32) {
        deckDownPoint = (x, y)
        winios_post_touch_down(x, y)
    }
    private func deckTouchMove(_ x: Int32, _ y: Int32) {
        if deckDownPoint != nil { deckDownPoint = (x, y) }
        winios_post_touch_move(x, y)
    }
    private func deckTouchUp(_ x: Int32, _ y: Int32) {
        deckDownPoint = nil
        winios_post_touch_up(x, y)
    }

    func deckUpdatePadLock(_ lock: Bool) {
        guard deckContacts.setLocked(lock) else { return }
        // A takeover must never resolve a tap, run a pending long press,
        // or send the remaining portion of a gesture after hiding the pad.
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

    /// This runs before aim mode, gesture recognition, pointer emulation
    /// and the foldable's software trackpad. Physical pointers pass through.
    private func deckFilter(_ touches: Set<UITouch>, _ phase: UITouch.Phase) -> Set<UITouch>? {
        deckUpdatePadLock(TouchMouseGate.padOverlay)
        let allowed = touches.filter { touch in
            guard touch.type == .direct || touch.type == .pencil else { return true }
            let id = ObjectIdentifier(touch)
            switch phase {
            case .began: return deckContacts.begin(id)
            case .ended, .cancelled: return deckContacts.finish(id)
            default: return deckContacts.accepted.contains(id)
            }
        }
        return allowed.isEmpty ? nil : allowed
    }
