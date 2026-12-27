// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Preferences for a virtual right stick. The physical pad, gyro and left stick
/// have separate input paths. Values are integers so a step on the controller
/// and a step on the touch slider save exactly the same profile.
struct DeckStickTuning: Codable, Equatable, Sendable {
    enum Mode: String, Codable { case stick, swipe }
    var mode = Mode.stick
    var sensitivity = 100
    var vertical = 100
    var precision = 70
    var deadZone = 4
    var compensation = 16
    var invertY = false

    var sanitized: Self {
        var p = self
        p.sensitivity = min(180, max(50, sensitivity))
        p.vertical = min(150, max(50, vertical))
        p.precision = min(100, max(0, precision))
        p.deadZone = min(15, max(0, deadZone))
        p.compensation = min(30, max(0, compensation))
        return p
    }

    /// A continuous radial curve. Ramp into an optional game's own dead zone
    /// instead of jumping straight to the compensation level on the first pixel.
    /// The rim still reaches full speed in every direction.
    func response(_ raw: CGPoint, compensate: Bool = true) -> CGPoint {
        let y = raw.y * Double(vertical) / 100
        let r = hypot(raw.x, y)
        let inner = Double(deadZone) / 100
        guard r.isFinite, r > inner else { return .zero }
        let u = min(1, (r - inner) / (1 - inner))
        let blend = Double(precision) * 0.008
        let fine = u * (1 - blend * (1 - u))
        // Smoothstep has zero slope at both ends. A small hand tremor near
        // centre must not pay the entire cost of the game's dead zone.
        let ramp = min(1, u / 0.22)
        let lift = compensate ? Double(compensation) / 100 * ramp * ramp * (3 - 2 * ramp) : 0
        let scale = (fine + (1 - fine) * lift) / r
        return CGPoint(x: raw.x * scale, y: y * scale * (invertY ? -1 : 1))
    }
}

/// One finger's local points, in UIKit coordinates. The view flips Y once
/// at the gamepad boundary. No averaging across fingers or input sessions.
struct DeckStickMotion {
    let tuning: DeckStickTuning
    let radius: Double
    let right: Bool
    let compensate: Bool
    private(set) var origin: CGPoint
    private var last: CGPoint
    private var lastSample: (point: CGPoint, time: TimeInterval)
    private var pendingDuration: TimeInterval = 0
    private static let maxSwipeHold = 0.050
    private var velocity = CGPoint.zero
    private var sliding = false
    private(set) var deadline: TimeInterval?
    private(set) var output = CGPoint.zero

    init(start: CGPoint, time: TimeInterval, diameter: Double, right: Bool,
         tuning: DeckStickTuning, compensate: Bool = true) {
        self.right = right
        self.tuning = tuning.sanitized
        self.compensate = compensate
        origin = start
        last = start
        lastSample = (start, time)
        let size = diameter.isFinite ? max(1, diameter) : 96
        // Resist the very short travel of a shrunk control. Do not grow
        // without bound when a player enlarges the artwork on iPad.
        radius = right ? min(52, max(27, size * 0.34)) * 100 / Double(self.tuning.sensitivity)
                       : max(1, size * 0.35)
    }

    var swiping: Bool { right && tuning.mode == .swipe }

    mutating func move(to point: CGPoint, time: TimeInterval, follow: Bool = false) {
        guard point.x.isFinite, point.y.isFinite, time.isFinite else { stop(); return }
        if swiping {
            swipe(to: point, time: time)
            return
        }
        var x = (point.x - origin.x) / radius
        var y = (point.y - origin.y) / radius
        let distance = hypot(x, y)
        guard distance.isFinite else { stop(); return }
        if follow, distance > 1 {
            x /= distance
            y /= distance
            origin = CGPoint(x: point.x - x * radius, y: point.y - y * radius)
        }
        if right {
            let next = tuning.response(CGPoint(x: x, y: y), compensate: compensate)
            // A spatial tolerance avoids adding a frame of latency. Always
            // publish rest, leaving rest, a reversal and reaching the rim.
            if output.x * next.x + output.y * next.y > 0,
               hypot(next.x, next.y) < 1, !follow,
               hypot(point.x - last.x, point.y - last.y) < min(0.4, Double(tuning.deadZone) * 0.07) {
                return
            }
            last = point
            output = next
        } else {
            // Keep the existing left-stick travel and full diagonal range.
            let length = max(1, hypot(x, y))
            output = CGPoint(x: x / length, y: y / length)
        }
    }

    private mutating func swipe(to point: CGPoint, time: TimeInterval) {
        let interval = time - lastSample.time
        guard interval > 0 else { return }
        // Each endpoint can round by half a timestamp ULP. Allow for both
        // at the two strict cutoffs without changing the measured duration.
        let timestampULP = max(time.ulp, lastSample.time.ulp)
        if let deadline, time >= deadline { stop() }
        let previous = lastSample.point
        lastSample = (point, time)
        // Filtered samples still count towards travel time, even if the
        // output has expired. Only a gap in samples indicates a pause.
        let maxFrame = 1.0 / 30
        let frame = min(interval, maxFrame)
        if interval > Self.maxSwipeHold + timestampULP {
            last = previous
            pendingDuration = 0
        }
        var elapsed = pendingDuration + frame
        var dx = point.x - last.x, dy = point.y - last.y
        let threshold = 0.6 + 0.12 * Double(tuning.deadZone)
        // A fresh flick that clears the start threshold on its own should
        // not be averaged over, or cancelled by, earlier drift.
        if elapsed > maxFrame + timestampULP, hypot(point.x - previous.x, point.y - previous.y) >= threshold {
            dx = point.x - previous.x
            dy = point.y - previous.y
            elapsed = frame
        }
        // A stationary finger never becomes a click or a standing turn. Let
        // small movements accumulate against the last accepted point.
        let reversing = velocity.x * dx + velocity.y * dy < 0
        let minimum = sliding ? (reversing ? min(threshold, 0.7) : 0.20) : threshold
        guard hypot(dx, dy) >= minimum else { pendingDuration = elapsed; return }
        pendingDuration = 0
        // Bound smoothing and expiry only after selecting the motion window.
        let duration = max(1.0 / 240, elapsed)
        let dt = min(maxFrame, duration)
        let speed = Double(tuning.sensitivity) / (100 * 460 * duration)
        let v = CGPoint(x: dx * speed, y: dy * speed)
        // A time constant, not a number of frames. Do not average through a
        // reversal or keep the tail of a fast flick on the next small motion.
        let mix = !sliding || reversing ? 1 : 1 - exp(-dt / 0.009)
        let limit = max(1, hypot(v.x, v.y) / 1.25)
        velocity.x += (v.x / limit - velocity.x) * mix
        velocity.y += (v.y / limit - velocity.y) * mix
        last = point
        sliding = true
        deadline = time + min(Self.maxSwipeHold, max(0.024, dt * 2.1))
        output = tuning.response(velocity, compensate: compensate)
    }

    /// UIKit sends no further move when a finger stops without lifting.
    /// An obsolete callback cannot centre a later swipe.
    @discardableResult mutating func expire(at time: TimeInterval) -> Bool {
        guard let deadline, time >= deadline else { return false }
        stop()
        return true
    }

    private mutating func stop() {
        output = .zero
        velocity = .zero
        sliding = false
        deadline = nil
    }
}

/// A direct contact keeps its destination through its entire lifetime.
/// Enabling the pad also revokes contacts that were already steering the mouse.
struct DeckTouchGate<ID: Hashable> {
    private(set) var locked = false
    private(set) var accepted: Set<ID> = []

    @discardableResult mutating func setLocked(_ value: Bool) -> Bool {
        guard locked != value else { return false }
        locked = value
        if value { accepted.removeAll(keepingCapacity: true) }
        return value
    }

    mutating func begin(_ id: ID) -> Bool {
        guard !locked else { return false }
        accepted.insert(id)
        return true
    }

    mutating func finish(_ id: ID) -> Bool {
        accepted.remove(id) != nil
    }
}

/// A pending wakeup can recheck a later swipe deadline, but would miss an earlier one.
struct DeckSwipeStop {
    private(set) var wakeup: TimeInterval?

    /// Returns true when the one-shot timer needs to be set, replaced or cancelled.
    mutating func update(deadline: TimeInterval?) -> Bool {
        guard deadline != wakeup else { return false }
        if let wakeup, let deadline, wakeup < deadline { return false }
        wakeup = deadline
        return true
    }
}
