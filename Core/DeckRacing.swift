// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Separate from the right stick and gyro aim. Angles are degrees per side,
/// smoothing is in milliseconds and the remaining sliders are percentages.
struct DeckRaceTuning: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable { case off, standard, easy }
    enum Response: String, CaseIterable { case steady, balanced, quick }
    var mode = Mode.off
    var lock = 45
    var deadZone = 2
    var precision = 40
    var smoothing = 40
    var compensation = 15
    var size = 100
    var inverted = false
    var swapped = false
    var stickPedals = false

    /// A steering preset must never change the pedal binding, preferred
    /// hand, direction or the current throttle mode.
    func applying(_ response: Response) -> Self {
        var t = self
        switch response {
        case .steady: (t.lock, t.deadZone, t.precision, t.smoothing) = (55, 3, 55, 60)
        case .balanced: (t.lock, t.deadZone, t.precision, t.smoothing) = (45, 2, 40, 40)
        case .quick: (t.lock, t.deadZone, t.precision, t.smoothing) = (35, 1, 25, 20)
        }
        return t
    }

    var sanitized: Self {
        var t = self
        t.lock = min(90, max(15, lock))
        t.deadZone = min(8, max(0, deadZone))
        t.precision = min(100, max(0, precision))
        t.smoothing = min(120, max(0, smoothing))
        t.compensation = min(30, max(0, compensation))
        t.size = min(135, max(75, size))
        return t
    }

    /// Ramp smoothly through a game's inner dead zone. A fractional turn
    /// just past centre should not jump to a 15% stick deflection.
    func response(degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let distance = abs(degrees) - Double(deadZone)
        guard distance > 0 else { return 0 }
        let span = max(1, Double(lock) - Double(deadZone))
        let u = min(1, distance / span)
        let fine = u * (1 - 0.008 * Double(precision) * (1 - u))
        let r = min(1, distance / min(4, span * 0.15))
        let lift = Double(compensation) * 0.01 * r * r * (3 - 2 * r)
        let magnitude = fine + lift * (1 - fine)
        return (degrees < 0) != inverted ? -magnitude : magnitude
    }
}

/// Core Motion's device axes are fixed to the glass. Positive screen-clockwise
/// steering is negative rotation about device Z, in either landscape orientation.
/// The direction of gravity projected onto the glass gives an absolute reference
/// for holding a bend. The gyro bridges low-confidence, near-horizontal poses.
struct DeckRaceWheel {
    struct Sample {
        let time: TimeInterval
        let gravityX, gravityY, rotationZ: Double

        var valid: Bool {
            time.isFinite && gravityX.isFinite && gravityY.isFinite &&
                rotationZ.isFinite && abs(rotationZ) < 100
        }
    }

    static let timeout = 0.25
    private var last: Sample?
    private var reference: Double?
    private var angle = 0.0
    private(set) var filtered = 0.0

    mutating func center() {
        self = Self()
    }

    mutating func update(_ sample: Sample, tuning: DeckRaceTuning) -> Double {
        guard sample.valid else {
            center()
            return 0
        }
        let projection = hypot(sample.gravityX, sample.gravityY)
        let roll = atan2(sample.gravityX, -sample.gravityY) * 180 / .pi
        let dt = sample.time - (last?.time ?? sample.time)
        if last == nil || dt > Self.timeout || dt < -0.000001 {
            center()
            if projection >= 0.32 { reference = roll }
            last = sample
            return 0
        }
        guard dt > 0, let prior = last else { return tuning.response(degrees: filtered) }
        last = sample

        var rate = -(sample.rotationZ + prior.rotationZ) * 90 / .pi
        // Without a gravity reference, a tiny steady bias otherwise becomes
        // a permanent turn during a long straight with the device lying flat.
        if reference == nil && abs(rate) < 0.35 { rate = 0 }
        angle += rate * dt
        if projection >= 0.32 {
            if let reference {
                // Shortest path across +/-180 degrees, including upside-down starts.
                let error = (roll - reference - angle).remainder(dividingBy: 360)
                let trust = min(1, (projection - 0.32) / 0.28)
                angle += error * (1 - exp(-dt * trust / 0.045))
            } else {
                reference = roll - angle
            }
        } else if projection < 0.22 {
            reference = nil
        }
        // Never reverse direction when the user turns past full lock.
        angle = min(160, max(-160, angle))
        // Use elapsed time, not the number of frames. Keep small corrections
        // calm while letting quick counter-steers and returns through.
        let speed = min(1, abs(rate) / 150)
        let tau = Double(tuning.smoothing) * 0.001 / (1 + 2 * speed)
        filtered += (angle - filtered) * (tau > 0 ? 1 - exp(-dt / tau) : 1)
        return tuning.response(degrees: filtered)
    }
}

enum DeckRaceKey: String, CaseIterable, Sendable {
    case wheel, brake, gas, secondBrake, a = "A", b = "B", x = "X", y = "Y", menu = "Menu"
}

/// One snapshot for both pedals, the wheel and the face buttons. The brake
/// wins even if another finger is still holding the accelerator.
struct DeckRaceFrame: Equatable {
    var steering = 0.0
    var throttle = 0.0
    var brake = 0.0
    var pressed = Set<DeckRaceKey>()
}

struct DeckRaceContacts<Finger: Hashable> {
    private struct Press {
        let key: DeckRaceKey
        let start: CGPoint
        var pressure = 1.0
        var steer: Double?
    }
    private var presses = [Finger: Press]()

    @discardableResult
    mutating func begin(_ finger: Finger, key: DeckRaceKey, at point: CGPoint) -> Bool {
        guard presses[finger] == nil, key != .wheel || !presses.values.contains(where: { $0.key == .wheel })
        else { return false }
        presses[finger] = Press(key: key, start: point)
        return true
    }

    mutating func move(_ finger: Finger, to point: CGPoint, travel: Double, tuning: DeckRaceTuning) {
        guard var press = presses[finger], travel > 0 else { return }
        switch press.key {
        case .wheel:
            let dx = point.x - press.start.x
            guard abs(dx) > 4 || press.steer != nil else { return }
            press.steer = tuning.response(degrees: dx / travel * Double(tuning.lock))
        case .gas, .brake, .secondBrake:
            // A tap always gives full pressure. Slide up to feather it.
            press.pressure = max(0.05, min(1, 1 + (point.y - press.start.y + 8) / travel))
        default: return
        }
        presses[finger] = press
    }

    /// A tap on the wheel recenters. Releasing a drag simply hands control
    /// back to motion, without silently changing the player's neutral pose.
    @discardableResult
    mutating func end(_ finger: Finger, cancelled: Bool = false) -> Bool {
        guard let press = presses.removeValue(forKey: finger) else { return false }
        return !cancelled && press.key == .wheel && press.steer == nil
    }

    func frame(mode: DeckRaceTuning.Mode, steering: Double) -> DeckRaceFrame {
        guard mode != .off else { return DeckRaceFrame() }
        var frame = DeckRaceFrame(steering: steering, throttle: mode == .easy ? 1 : 0)
        for press in presses.values {
            frame.pressed.insert(press.key)
            switch press.key {
            case .wheel: if let steer = press.steer { frame.steering = steer }
            case .gas: frame.throttle = max(frame.throttle, press.pressure)
            case .brake, .secondBrake: frame.brake = max(frame.brake, press.pressure)
            default: break
            }
        }
        if frame.brake > 0 { frame.throttle = 0 }
        return frame
    }
}
