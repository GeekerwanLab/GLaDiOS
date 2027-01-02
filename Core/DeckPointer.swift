// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Standard leaves the game's existing trackpad, aiming and custom gestures alone.
/// The other modes share the same recognizer and keep independent edits.
enum DeckPointerStyle: String, Codable, CaseIterable, Sendable {
    case standard, rts, crpg, novel, cards, builder, adventure, grid, tactics, action, survival, inventory, custom
}

enum DeckPointerGesture: String, CaseIterable, Sendable {
    case tap, hold, drag, twoTap, twoDrag, up, down, left, right

    var choices: [DeckPointerAction] {
        switch self {
        case .drag, .twoDrag:
            return [.left, .middle, .right, .hover, .shiftLeft, .shiftRight,
                    .arrows, .wasd, .moveArrows, .moveWASD, .scroll, .swipes, .off]
        default:
            var options: [DeckPointerAction] = [.left, .right, .middle, .shiftLeft, .shiftRight,
                                               .wheelUp, .wheelDown, .space, .enter, .escape, .tab,
                                               .pageUp, .pageDown]
            if self == .hold { options += [.hover, .contextDrag, .alt, .control] }
            return options + [.shortcut, .off]
        }
    }
}

enum DeckPointerAction: String, Codable, Sendable {
    case left, right, middle, shiftLeft, shiftRight, hover, contextDrag
    case wheelUp, wheelDown, space, enter, escape, tab, pageUp, pageDown, alt, control
    case arrows, wasd, moveArrows, moveWASD, scroll, swipes, shortcut, off

    var movesPlayer: Bool { self == .moveArrows || self == .moveWASD }

    var button: UInt32? {
        switch self {
        case .left, .shiftLeft: 0
        case .right, .shiftRight: 1
        case .middle: 2
        default: nil
        }
    }

    /// The stored touch layout and the Mac adapter share these virtual key codes.
    var key: Int32? {
        switch self {
        case .shiftLeft, .shiftRight: 0x10
        case .control: 0x11
        case .alt: 0x12
        case .enter: 0x0D
        case .space: 0x20
        case .escape: 0x1B
        case .tab: 0x09
        case .pageUp: 0x21
        case .pageDown: 0x22
        default: nil
        }
    }
}

/// Keep the same virtual key codes as the on-screen keyboard. Both guest
/// adapters implement the entire set, including the function and arrow keys.
struct DeckPointerShortcut: Codable, Equatable, Sendable {
    enum Modifier: Int32, CaseIterable, Codable, Sendable {
        case none = 0, shift = 0x10, control = 0x11, alt = 0x12
    }
    var key: Int32
    var modifier: Modifier = .none
    var codes: [Int32] { modifier == .none ? [key] : [modifier.rawValue, key] }
    static let letters: [Int32] = Array(0x41...0x5A)
    static let numbers: [Int32] = Array(0x31...0x39) + [0x30]
    static let functions: [Int32] = Array(0x70...0x7B)
    static let arrows: [Int32] = [0x25, 0x26, 0x28, 0x27]
    static let supported = Set(letters + numbers + functions + arrows)
}

struct DeckPointerMap: Codable, Equatable, Sendable {
    enum Twist: String, Codable, Sendable { case qe, eq }
    enum Sidebar: String, Codable, Sendable { case left, right }
    private var bindings: [String: DeckPointerAction] = [:]
    private var shortcuts: [String: DeckPointerShortcut] = [:]
    var holdMS = 400
    var threshold = 10
    var wheelStep = 22
    var pinch = true
    var reverse = false
    var reversePan = false
    // Absent on previously saved maps. No feature is inferred from
    // the current game once the player has saved their own bindings.
    var twist: Twist?
    var sidebar: Sidebar?
    var sidebarPosition: Int?
    var stopPanAtRest: Bool?

    // Older profiles used a single reverse flag for both motions. Inherit
    // that direction until the user chooses different scroll and zoom axes.
    private var naturalScroll: Bool?
    var scrollsWithFinger: Bool {
        get { naturalScroll ?? reverse }
        set { naturalScroll = newValue == reverse ? nil : newValue }
    }

    mutating func reverseZoom() {
        let saved = scrollsWithFinger
        reverse.toggle()
        scrollsWithFinger = saved
    }

    var usesCameraKeys: Bool {
        [DeckPointerGesture.drag, .twoDrag].contains { self[$0] == .arrows || self[$0] == .wasd }
    }

    func sameActions(as other: Self) -> Bool {
        bindings == other.bindings && shortcuts == other.shortcuts && pinch == other.pinch && twist == other.twist
    }

    subscript(_ gesture: DeckPointerGesture) -> DeckPointerAction {
        get { bindings[gesture.rawValue] ?? .off }
        set {
            bindings[gesture.rawValue] = newValue == .off ? nil : newValue
            if newValue != .shortcut { shortcuts[gesture.rawValue] = nil }
        }
    }

    func shortcut(_ gesture: DeckPointerGesture) -> DeckPointerShortcut? {
        shortcuts[gesture.rawValue]
    }

    mutating func bind(_ gesture: DeckPointerGesture, to shortcut: DeckPointerShortcut) {
        guard gesture.choices.contains(.shortcut), DeckPointerShortcut.supported.contains(shortcut.key) else { return }
        self[gesture] = .shortcut
        shortcuts[gesture.rawValue] = shortcut
    }

    // Most games use an unmodified preset. Reuse its bindings for the
    // lifetime of a gesture, including 120 Hz motion on a large iPad.
    private static let defaults = Dictionary(uniqueKeysWithValues: DeckPointerStyle.allCases.map { ($0, makePreset($0)) })

    static func preset(_ style: DeckPointerStyle) -> Self { defaults[style] ?? Self() }

    private static func makePreset(_ style: DeckPointerStyle) -> Self {
        var map = Self()
        guard style != .standard else { return map }
        map[.tap] = .left
        if style == .custom {
            map.pinch = false
            return map
        }
        map[.hold] = .right
        map[.twoTap] = .right
        map[.up] = .wheelUp
        map[.down] = .wheelDown
        switch style {
        case .rts:
            map[.drag] = .left
            map[.twoDrag] = .arrows
            map.threshold = 7
            map.holdMS = 350
        case .crpg:
            map[.hold] = .contextDrag
            map[.drag] = .hover
            map[.twoDrag] = .wasd
            map.stopPanAtRest = true
            map.twist = .qe
            map.sidebar = .right
        case .novel:
            map[.drag] = .swipes
            map[.twoTap] = .space
            map[.twoDrag] = .scroll
            map.pinch = false
            map.threshold = 16
            map.holdMS = 500
            map.wheelStep = 36
        case .cards:
            map[.drag] = .left
            map[.hold] = .hover
            map[.twoDrag] = .scroll
            map.pinch = false
            map.holdMS = 350
            map.wheelStep = 28
            map.scrollsWithFinger = true
        case .builder:
            map[.drag] = .left
            map[.twoDrag] = .middle
            map.threshold = 7
            map.holdMS = 500
        case .adventure:
            map[.drag] = .hover
            map[.twoTap] = .escape
            map[.twoDrag] = .scroll
            map.pinch = false
            map.scrollsWithFinger = true
            map.threshold = 7
        case .grid:
            // One key pulse on lift. A resting finger must never click the board.
            map[.tap] = .off
            map[.hold] = .off
            map[.drag] = .swipes
            map.bind(.left, to: .init(key: 0x25))
            map.bind(.up, to: .init(key: 0x26))
            map.bind(.right, to: .init(key: 0x27))
            map.bind(.down, to: .init(key: 0x28))
            map[.twoTap] = .enter
            map.pinch = false
            map.threshold = 16
            map.holdMS = 850
        case .tactics:
            map[.drag] = .middle
            map[.hold] = .hover
            map[.twoDrag] = .swipes
            map.bind(.left, to: .init(key: 0x51))
            map.bind(.right, to: .init(key: 0x45))
            map[.up] = .tab
            map[.down] = .escape
            map.threshold = 12
        case .action:
            map[.hold] = .left
            map[.drag] = .left
            map[.twoDrag] = .right
            map.holdMS = 200
            map.threshold = 5
            map.pinch = false
        case .survival:
            map[.hold] = .off
            map[.drag] = .moveWASD
            map[.twoTap] = .escape
            map[.twoDrag] = .hover
            map.threshold = 8
            map.pinch = false
        case .inventory:
            map[.drag] = .scroll
            map[.hold] = .left
            map[.twoDrag] = .hover
            map.wheelStep = 32
            map.scrollsWithFinger = true
            map.pinch = false
        case .standard, .custom: break
        }
        return map
    }

    var sanitized: Self {
        var map = self
        map.holdMS = min(850, max(200, holdMS))
        map.threshold = min(24, max(4, threshold))
        map.wheelStep = min(50, max(8, wheelStep))
        if let sidebarPosition { map.sidebarPosition = min(1000, max(0, sidebarPosition)) }
        map.shortcuts = shortcuts.filter { name, key in
            bindings[name] == .shortcut && DeckPointerShortcut.supported.contains(key.key) &&
                DeckPointerGesture(rawValue: name)?.choices.contains(.shortcut) == true
        }
        map.bindings = bindings.filter { name, action in
            action != .off && DeckPointerGesture(rawValue: name)?.choices.contains(action) == true &&
                (action != .shortcut || map.shortcuts[name] != nil)
        }
        return map
    }
}

struct DeckPointerProfile: Codable, Equatable, Sendable {
    var style = DeckPointerStyle.standard
    private var maps: [String: DeckPointerMap] = [:]
    /// A nil override keeps the original connection policy for existing layouts.
    private var keepConnected: Bool?

    var keepPad: Bool {
        get { keepConnected ?? (style != .standard) }
        set { keepConnected = newValue }
    }

    var map: DeckPointerMap {
        get { map(for: style) }
        set {
            guard style != .standard else { return }
            let next = newValue.sanitized
            maps[style.rawValue] = next == .preset(style) ? nil : next
        }
    }

    func map(for choice: DeckPointerStyle) -> DeckPointerMap {
        maps[choice.rawValue] ?? .preset(choice)
    }

    mutating func reset() { maps[style.rawValue] = nil }

    /// Copy the edited mapping without changing the source or connection policy.
    mutating func copyToCustom() {
        guard style != .standard, style != .custom else { return }
        let source = map
        style = .custom
        map = source
    }

    static func load(_ data: Data?) -> Self {
        guard let data, var profile = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        profile.maps = profile.maps.mapValues { $0.sanitized }.filter { name, map in
            guard let style = DeckPointerStyle(rawValue: name), style != .standard else { return false }
            return map != .preset(style)
        }
        return profile
    }
}

/// Positions are in the unscaled touch surface. Map them to the guest only at
/// delivery, using the same transform as the picture. Wheel units are notches.
enum DeckPointerEvent: Equatable, Sendable {
    case point(CGPoint)
    case button(UInt32, down: Bool, at: CGPoint)
    case key(Int32, down: Bool)
    case wheel(Int32, at: CGPoint)
}

/// One decision per contact group. No tap timeout or speculative button down.
/// A second finger can replace an uncommitted tap but never inherit a drag.
struct DeckPointerRecognizer<ID: Hashable> {
    private struct Finger {
        let id: ID
        let origin: CGPoint
        var point: CGPoint
    }
    private enum State: Equatable {
        case idle, pending, motion(DeckPointerAction), zoom, rotating, cameraRest, consumed
    }

    let map: DeckPointerMap
    private var fingers: [Finger] = []
    private var state = State.idle
    private var start = CGPoint.zero
    private var anchor = CGPoint.zero
    private var last = CGPoint.zero
    private var initialSpan: CGFloat = 0
    private var initialAngle: CGFloat = 0
    private var rotationAngle: CGFloat = 0
    private var panSample = CGPoint.zero
    private var pickupStep: CGPoint?
    private var lastSpan: CGFloat = 0
    private enum Deferred { case zoom(CGFloat), rotation }
    private var deferred: Deferred?
    private var joinedAt: TimeInterval = 0
    private var tapEligible = false
    private var carry: CGFloat = 0
    private var keys: [Int32] = []
    private var button: UInt32?
    private(set) var deadline: TimeInterval?

    init(_ map: DeckPointerMap) { self.map = map.sanitized }
    var active: Bool { !fingers.isEmpty }
    private var canReframe: Bool {
        map[.drag] == .hover && (map[.twoDrag] == .wasd || map[.twoDrag] == .arrows)
    }
    var awaitingContextDrag: Bool {
        fingers.count == 1 && map[.hold] == .contextDrag &&
            (state == .pending || (state == .motion(.contextDrag) && button == nil))
    }
    private var center: CGPoint {
        guard fingers.count == 2 else { return fingers[0].point }
        let a = fingers[0].point, b = fingers[1].point
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }
    private var span: CGFloat {
        guard fingers.count == 2 else { return 0 }
        let a = fingers[0].point, b = fingers[1].point
        return hypot(a.x - b.x, a.y - b.y)
    }

    private var angle: CGFloat {
        let a = fingers[0].point, b = fingers[1].point
        return atan2(b.y - a.y, b.x - a.x)
    }

    /// A twist can cross the -π/π seam, including with the right finger down first.
    private func turn(from start: CGFloat) -> CGFloat {
        let change = angle - start
        if change > .pi { return change - 2 * .pi }
        if change < -.pi { return change + 2 * .pi }
        return change
    }

    mutating func begin(_ id: ID, at point: CGPoint, time: TimeInterval) -> [DeckPointerEvent] {
        guard point.x.isFinite, point.y.isFinite, time.isFinite else { return cancel() }
        guard !fingers.contains(where: { $0.id == id }) else { return [] }
        // Once a movement drag owns the direction keys, an extra contact
        // must not stop the player or move the origin. Only its owner steers.
        if case let .motion(action) = state, action.movesPlayer { return [] }
        fingers.append(Finger(id: id, origin: point, point: point))
        if fingers.count == 1 {
            state = .pending
            anchor = point
            tapEligible = true
            deadline = time + Double(map.holdMS) / 1000
        } else {
            deadline = nil
            // A player scanning the scene can add a finger to frame the
            // target. Start at the current pair, without arming a right click.
            let inspecting = state == .motion(.contextDrag) && button == nil
            if fingers.count == 2, canReframe, state == .motion(.hover) || inspecting || state == .cameraRest {
                state = .pending
                tapEligible = false
            }
            guard fingers.count == 2, state == .pending else {
                state = .consumed
                return release()
            }
            joinedAt = time
        }
        start = center
        last = start
        initialSpan = span
        if fingers.count == 2, map.twist != nil { initialAngle = angle }
        lastSpan = initialSpan
        deferred = nil
        carry = 0
        return []
    }

    mutating func hold(at time: TimeInterval) -> [DeckPointerEvent] {
        guard let deadline, time >= deadline else { return [] }
        self.deadline = nil
        if state == .motion(.contextDrag), button == 0 {
            if let pickupStep {
                self.pickupStep = nil
                last = pickupStep
                self.deadline = time + 0.065
                return [.point(last)]
            }
            guard center != last else { return [] }
            last = center
            return [.point(last)]
        }
        if state == .rotating { return setKeys([]) }
        if state == .motion(.wasd) || state == .motion(.arrows) {
            // A paused map drag can continue in either direction without
            // first crossing the point where the fingers originally landed.
            start = center
            return setKeys([])
        }
        guard state == .pending, fingers.count == 1 else { return [] }
        let action = map[.hold]
        // With no hold binding, a resting finger can still start a swipe
        // or a drag. Lifting it in place must never send the tap action.
        if action == .off {
            tapEligible = false
            return []
        }
        state = .motion(action)
        // Show the tooltip immediately. A stationary lift opens the context
        // menu. Lifting a dragged item must never right-click the destination.
        if action == .contextDrag { return [.point(anchor)] }
        return press(action, at: anchor, gesture: .hold)
    }

    /// Update both fingers before choosing pan or pinch. Processing a single
    /// UIKit batch as two successive moves can turn a parallel pan into zoom.
    mutating func move(_ points: [ID: CGPoint], time: TimeInterval = 0) -> [DeckPointerEvent] {
        move(time: time) { points[$0] }
    }

    private func isTwist(distance: CGFloat, spread: CGFloat) -> Bool {
        guard fingers.count == 2, map.twist != nil, initialSpan >= 44, span >= 32 else { return false }
        // Compare tangential travel with both radial travel (zoom) and
        // centroid travel (pan). Keep widely spaced parallel fingers stable.
        let delta = abs(turn(from: initialAngle))
        let arc = delta * min(span, initialSpan)
        return delta >= 0.08 && arc >= max(16, CGFloat(map.threshold) * 1.4) &&
            arc > distance * 1.45 && arc > abs(spread) * 1.25
    }

    mutating func move(time: TimeInterval = 0, location: (ID) -> CGPoint?) -> [DeckPointerEvent] {
        guard active, state != .consumed else { return [] }
        var changed = 0
        for i in fingers.indices {
            guard let p = location(fingers[i].id), p != fingers[i].point else { continue }
            guard p.x.isFinite, p.y.isFinite else { return cancel() }
            fingers[i].point = p
            if fingers.count == 2, tapEligible {
                let origin = fingers[i].origin
                if hypot(p.x - origin.x, p.y - origin.y) >= CGFloat(map.threshold) { tapEligible = false }
            }
            changed += 1
        }
        guard changed > 0 else { return [] }
        let p = center
        let dx = p.x - start.x, dy = p.y - start.y
        let distance = hypot(dx, dy)
        let spread = span - initialSpan
        guard distance.isFinite, spread.isFinite else { return cancel() }
        // The game can keep the main thread busy past the hold deadline.
        // Honor the first post-hold movement even if its timer is still queued.
        var events = state == .pending && map[.hold] == .contextDrag ? hold(at: time) : []
        if state == .pending {
            let threshold = CGFloat(map.threshold)
            let mayDefer = changed == 1 && deferred == nil
            deferred = nil
            if isTwist(distance: distance, spread: spread) {
                tapEligible = false
                if mayDefer { deferred = .rotation; return [] }
                state = .rotating
                rotationAngle = initialAngle
            } else if fingers.count == 2, abs(spread) >= max(12, threshold), abs(spread) > distance * 1.4 {
                // UIKit can deliver the two sides of a parallel pan in
                // separate callbacks. Give its trailing finger one update
                // to catch up before committing to zoom, without a timer.
                if mayDefer {
                    tapEligible = false
                    deferred = .zoom(spread)
                    return []
                }
                state = map.pinch ? .zoom : .consumed
            } else if distance >= threshold {
                let action = map[fingers.count == 1 ? .drag : .twoDrag]
                state = .motion(action)
                deadline = nil
                if let index = action.button {
                    // Keep aimed drags on the same target as a two-finger tap.
                    // A middle-button pan follows the midpoint of both fingers.
                    events = press(action, at: index == 2 ? start : anchor)
                }
            } else { return [] }
        }
        switch state {
        case .rotating:
            guard span >= 32 else { state = .consumed; deadline = nil; return release() }
            let turn = turn(from: rotationAngle)
            guard abs(turn) >= 0.025 else { return [] }
            rotationAngle = angle
            // Stop when the fingers stop moving, even before the first lift.
            deadline = time + 0.085
            let clockwise = turn > 0
            events += setKeys([(clockwise == (map.twist == .qe)) ? 0x45 : 0x51])
        case .zoom:
            events += wheel(span - lastSpan)
            lastSpan = span
        case let .motion(action):
            if action == .contextDrag {
                if button == nil {
                    guard distance >= CGFloat(map.threshold) else { return [] }
                    // BG3 samples the drag source on the first motion after
                    // mouse down. Give it a short step inside the original
                    // slot before catching up with a fast cross-party drag.
                    events += press(.left, at: anchor)
                    let scale = min(1, 5 / distance)
                    pickupStep = CGPoint(x: anchor.x + dx * scale, y: anchor.y + dy * scale)
                    deadline = time + 0.05
                    return events
                }
                // Keep just the newest destination, including a paused drag.
                if deadline != nil { return hold(at: time) }
            }
            if button != nil || action == .hover {
                let target = fingers.count == 2 && (button == 0 || button == 1) ? fingers[0].point : p
                if last != target { events.append(.point(target)) }
                last = target
                return events
            } else if action == .scroll {
                events += wheel(last.y - p.y)
            } else if action == .arrows || action == .wasd || action.movesPlayer {
                // A character follows the thumb. Camera pans pull the map
                // in the opposite direction unless the player reverses them.
                let follow = action.movesPlayer || map.reversePan
                let arrows = action == .arrows || action == .moveArrows
                let horizontal: Int32 = (dx > 0) == follow ? (arrows ? 0x27 : 0x44) : (arrows ? 0x25 : 0x41)
                let vertical: Int32 = (dy > 0) == follow ? (arrows ? 0x28 : 0x53) : (arrows ? 0x26 : 0x57)
                // A held axis needs less deflection to stay active. Avoid
                // key chatter near diagonals and while resting at the origin.
                let threshold = CGFloat(map.threshold)
                var desired: [Int32] = []
                if distance >= (keys.isEmpty ? threshold : threshold * 0.65) {
                    if abs(dx) > distance * (keys.contains(horizontal) ? 0.32 : 0.42) { desired.append(horizontal) }
                    if abs(dy) > distance * (keys.contains(vertical) ? 0.32 : 0.42) { desired.append(vertical) }
                }
                if !action.movesPlayer, map.stopPanAtRest == true {
                    // WASD is full speed even on a slow drag. Limit each
                    // pulse to one step of travel to keep small nudges local.
                    let step: CGFloat = 24
                    if desired.isEmpty {
                        deadline = nil
                    } else if keys != desired || hypot(p.x - panSample.x, p.y - panSample.y) >= step {
                        panSample = p
                        deadline = time + 0.042
                    }
                    // Keep the origin for small diagonal corrections.
                    // Advance it on longer drags so a reversal still works
                    // near the screen edge.
                    if max(abs(dx), abs(dy)) > step * 2 {
                        let scale = step / distance
                        start = CGPoint(x: p.x - dx * scale, y: p.y - dy * scale)
                    }
                }
                events += setKeys(desired)
            }
        default: break
        }
        last = p
        return events
    }

    mutating func end(_ id: ID, time: TimeInterval) -> [DeckPointerEvent] {
        guard let index = fingers.firstIndex(where: { $0.id == id }) else { return [] }
        // A short flick can finish inside the pickup interval. Deliver
        // its final position before releasing the item.
        let pickingUp = state == .motion(.contextDrag) && button == 0
        pickupStep = nil
        var events = hold(at: pickingUp ? deadline ?? time : time)
        // A transient contact can begin and end in the very same sample.
        // A right click would dismiss the spell being aimed.
        if fingers.count == 2, canReframe, time <= joinedAt { tapEligible = false }
        // Slide a finger back into reach for the next pan, pinch or twist.
        // The remaining finger can move but cannot aim, click or drag an item.
        let reframe = fingers.count == 2 && canReframe &&
            (state == .zoom || state == .rotating || state == .motion(.wasd) || state == .motion(.arrows) ||
             (state == .pending && !tapEligible))
        if state == .pending, case .zoom(let spread) = deferred, map.pinch {
            // A quick one-sided pinch may have just one position update.
            events += wheel(spread)
        } else if state == .pending, tapEligible, fingers.count == 1 || time <= joinedAt + 0.45 {
            // Aim a two-finger command at the first contact, not halfway to
            // the assisting finger. The other lift is always inert.
            let gesture: DeckPointerGesture = fingers.count == 1 ? .tap : .twoTap
            events += press(map[gesture], at: anchor, gesture: gesture)
        } else if state == .motion(.contextDrag), button == nil {
            events += press(.right, at: anchor)
        } else if state == .motion(.swipes) {
            let x = last.x - start.x, y = last.y - start.y
            // A diagonal lift is ambiguous. In particular, a slight drift
            // when rotating a tactics camera must not send Tab or Escape.
            let travel = max(abs(x), abs(y))
            if travel >= max(26, CGFloat(map.threshold) * 1.6), travel > min(abs(x), abs(y)) * 1.15 {
                let direction: DeckPointerGesture = abs(x) > abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .down : .up)
                events += press(map[direction], at: anchor, gesture: direction)
            }
        }
        events += release()
        deadline = nil
        fingers.remove(at: index)
        state = reframe ? .cameraRest : active ? .consumed : .idle
        return events
    }

    mutating func cancel() -> [DeckPointerEvent] {
        deadline = nil
        deferred = nil
        state = .idle
        fingers.removeAll(keepingCapacity: true)
        return release()
    }

    private mutating func wheel(_ delta: CGFloat) -> [DeckPointerEvent] {
        carry += delta
        let step = CGFloat(map.wheelStep)
        let ticks = (carry / step).rounded(.towardZero)
        guard ticks != 0 else { return [] }
        carry -= ticks * step
        // Bound a jump after a dropped frame. One event, never a loop of
        // queued notches waiting to run after the player has lifted.
        let count = Int32(min(6, max(-6, ticks)))
        let reverse = state == .motion(.scroll) ? map.scrollsWithFinger : map.reverse
        return [.wheel(reverse ? -count : count, at: start)]
    }

    private mutating func setKeys(_ next: [Int32]) -> [DeckPointerEvent] {
        guard keys != next else { return [] }
        var events = keys.filter { !next.contains($0) }.map { DeckPointerEvent.key($0, down: false) }
        events += next.filter { !keys.contains($0) }.map { .key($0, down: true) }
        keys = next
        return events
    }

    private mutating func press(_ action: DeckPointerAction, at point: CGPoint,
                                gesture: DeckPointerGesture? = nil) -> [DeckPointerEvent] {
        if let gesture, let chord = map.shortcut(gesture) { return setKeys(chord.codes) }
        var events = action.key.map { setKeys([$0]) } ?? []
        if let b = action.button {
            button = b
            last = point
            events.append(.button(b, down: true, at: point))
        } else if action == .hover {
            events.append(.point(point))
        } else if action == .wheelUp || action == .wheelDown {
            events.append(.wheel(action == .wheelUp ? 1 : -1, at: point))
        }
        return events
    }

    private mutating func release() -> [DeckPointerEvent] {
        pickupStep = nil
        var events = [DeckPointerEvent]()
        if let button {
            events.append(.button(button, down: false, at: last))
            self.button = nil
        }
        if let first = keys.first, (0x10...0x12).contains(first) { keys.reverse() }
        events += setKeys([])
        return events
    }
}

/// The same virtual key or mouse button can belong to an on-screen control
/// and a gesture. Only publish the first down and the final up to the game.
struct DeckPointerHolds {
    private var counts: [Int32: Int] = [:]

    mutating func edge(_ code: Int32, down: Bool) -> Bool {
        let old = counts[code] ?? 0
        guard down || old > 0 else { return false }
        let next = old + (down ? 1 : -1)
        counts[code] = next > 0 ? next : nil
        return old == 0 || next == 0
    }
}
