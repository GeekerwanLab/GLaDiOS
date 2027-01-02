// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class RacingTests: XCTestCase {
    private let standard = DeckRaceTuning(mode: .standard)

    private func sample(_ time: Double, _ angle: Double, _ rate: Double = 0, tilt: Double = 0.85) -> DeckRaceWheel.Sample {
        let roll = angle * .pi / 180
        return .init(time: time, gravityX: sin(roll) * tilt, gravityY: -cos(roll) * tilt,
                     rotationZ: -rate * .pi / 180)
    }

    func testProfileDefaultsLimitsAndEncoding() throws {
        XCTAssertEqual(DeckRaceTuning().mode, .off)
        let bad = DeckRaceTuning(mode: .easy, lock: 0, deadZone: 33, precision: -10, smoothing: -5,
                                 compensation: 40, size: 0, inverted: true, swapped: true)
        let clean = try JSONDecoder().decode(DeckRaceTuning.self, from: JSONEncoder().encode(bad)).sanitized
        XCTAssertEqual(clean, DeckRaceTuning(mode: .easy, lock: 15, deadZone: 8, precision: 0, smoothing: 0,
                                            compensation: 30, size: 75, inverted: true, swapped: true))
        XCTAssertEqual(clean.response(degrees: 15), -1)
        XCTAssertEqual(clean.response(degrees: .nan), 0)
        XCTAssertEqual(clean.response(degrees: .infinity), 0)
    }

    func testCurveHasNoJumpAndReachesBothStops() {
        for lock in [15, 45, 90] {
            for dead in [0, 2, 8] {
                for boost in [0, 15, 30] {
                    let t = DeckRaceTuning(lock: lock, deadZone: dead, precision: 90, compensation: boost)
                    XCTAssertEqual(t.response(degrees: Double(dead)), 0)
                    XCTAssertLessThan(t.response(degrees: Double(dead) + 0.001), 0.001)
                    XCTAssertEqual(t.response(degrees: Double(lock)), 1)
                    XCTAssertEqual(t.response(degrees: -110), -1)
                    var last = 0.0
                    for i in 1...1000 {
                        let degrees = Double(i) * 0.1
                        let value = t.response(degrees: degrees)
                        XCTAssertEqual(value, -t.response(degrees: -degrees))
                        XCTAssertTrue(value >= last && value <= 1)
                        last = value
                    }
                }
            }
        }
        XCTAssertGreaterThan(standard.response(degrees: 6), 0.15)
        XCTAssertLessThan(standard.response(degrees: 6), 0.25)
    }

    func testPresetsLeavePedalBindingsAndHandednessAlone() {
        let saved = DeckRaceTuning(mode: .easy, compensation: 23, size: 115, inverted: true, swapped: true, stickPedals: true)
        let quick = saved.applying(.quick)
        let steady = saved.applying(.steady)
        XCTAssertEqual(quick.applying(.balanced), saved)
        XCTAssertEqual(steady.applying(.balanced), saved)
        XCTAssertGreaterThan(abs(quick.response(degrees: 16)), abs(saved.response(degrees: 16)))
        XCTAssertGreaterThan(abs(saved.response(degrees: 16)), abs(steady.response(degrees: 16)))
    }

    func testHoldBendAndRecenterInEveryOrientation() {
        for start in [-179.0, -95, 0, 87, 175] {
            for sign in [-1.0, 1.0] {
                var wheel = DeckRaceWheel()
                XCTAssertEqual(wheel.update(sample(0, start), tuning: standard), 0)
                for i in 1...120 {
                    let angle = start + sign * Double(min(i, 30))
                    let value = wheel.update(sample(Double(i) * 0.01, angle, i <= 30 ? sign * 100 : 0), tuning: standard)
                    if i >= 55 {
                        XCTAssertEqual(value, standard.response(degrees: 30 * sign), accuracy: 0.002)
                    }
                }
                wheel.center()
                XCTAssertEqual(wheel.update(sample(1.21, start + sign * 30), tuning: standard), 0)
                for i in 122...220 {
                    XCTAssertEqual(wheel.update(sample(Double(i) * 0.01, start + sign * 30 + sin(Double(i))), tuning: standard), 0)
                }
            }
        }
    }

    func testGyroBridgesFlatPoseAndStaleSamplesInvalidateReference() {
        var wheel = DeckRaceWheel()
        for i in 0...6000 {
            XCTAssertEqual(wheel.update(sample(Double(i) / 100, 0, 0.2, tilt: 0.01), tuning: standard), 0)
        }
        wheel.center()
        for i in 0...35 {
            _ = wheel.update(sample(Double(i) * 0.01, 0, 90, tilt: 0.01), tuning: standard)
        }
        XCTAssertGreaterThan(wheel.filtered, 28)
        let prior = wheel.filtered
        _ = wheel.update(sample(0.35, 140), tuning: standard)
        XCTAssertEqual(prior, wheel.filtered)
        XCTAssertEqual(wheel.update(sample(1, 50), tuning: standard), 0)
        XCTAssertEqual(wheel.update(sample(1.01, 70, .nan), tuning: standard), 0)
        XCTAssertEqual(wheel.update(sample(1.02, 70), tuning: standard), 0)
        XCTAssertEqual(wheel.update(sample(0.9, -30), tuning: standard), 0)
    }

    func testFrameRateIndependenceAndFastReturn() {
        func sweep(hz: Int) -> [Double] {
            var wheel = DeckRaceWheel(), result = [Double]()
            for i in 0...(2 * hz) {
                let t = Double(i) / Double(hz)
                let value = wheel.update(sample(t, sin(t * .pi * 2) * 38, cos(t * .pi * 2) * 76 * .pi), tuning: standard)
                if i % (hz / 10) == 0 { result.append(value) }
            }
            return result
        }
        let reference = sweep(hz: 200)
        for hz in [30, 60, 100, 120] {
            for (a, b) in zip(sweep(hz: hz), reference) { XCTAssertEqual(a, b, accuracy: 0.055) }
        }
        var wheel = DeckRaceWheel()
        for i in 0...46 {
            let a = Double(min(i, 40 - i)) * 2
            let rate = i <= 20 ? 200.0 : i <= 40 ? -200.0 : 0
            _ = wheel.update(sample(Double(i) / 100, max(0, a), rate), tuning: standard)
        }
        XCTAssertEqual(standard.response(degrees: wheel.filtered), 0)
    }

    func testPedalsBrakePriorityAndMultitouch() {
        var fingers = DeckRaceContacts<Int>()
        XCTAssertEqual(fingers.frame(mode: .standard, steering: 0), DeckRaceFrame())
        XCTAssertEqual(fingers.frame(mode: .easy, steering: 0).throttle, 1)
        fingers.begin(1, key: .gas, at: .zero)
        fingers.move(1, to: CGPoint(x: 0, y: -58), travel: 100, tuning: standard)
        XCTAssertEqual(fingers.frame(mode: .standard, steering: 0).throttle, 0.5)
        fingers.begin(2, key: .brake, at: .zero)
        fingers.begin(3, key: .secondBrake, at: .zero)
        fingers.begin(4, key: .a, at: .zero)
        fingers.end(2)
        for mode in [DeckRaceTuning.Mode.standard, .easy] {
            let frame = fingers.frame(mode: mode, steering: -0.5)
            XCTAssertEqual(frame.steering, -0.5)
            XCTAssertTrue(frame.pressed.contains(.a))
            XCTAssertEqual(frame.throttle, 0)
            XCTAssertEqual(frame.brake, 1)
        }
        fingers.end(3)
        XCTAssertEqual(fingers.frame(mode: .standard, steering: 0).throttle, 0.5)
        XCTAssertEqual(fingers.frame(mode: .easy, steering: 0).throttle, 1)
        XCTAssertEqual(fingers.frame(mode: .off, steering: 0.8), DeckRaceFrame())
    }

    func testWheelOnlyRecentersOnTap() {
        var fingers = DeckRaceContacts<Int>()
        XCTAssertTrue(fingers.begin(1, key: .wheel, at: .zero))
        XCTAssertFalse(fingers.begin(2, key: .wheel, at: .zero))
        fingers.move(1, to: .init(x: -90, y: 0), travel: 80, tuning: standard)
        XCTAssertEqual(fingers.frame(mode: .standard, steering: 0.4).steering, -1)
        XCTAssertFalse(fingers.end(1))
        XCTAssertEqual(fingers.frame(mode: .standard, steering: 0.4).steering, 0.4)
        fingers.begin(3, key: .wheel, at: .zero)
        XCTAssertFalse(fingers.end(3, cancelled: true))
        fingers.begin(4, key: .wheel, at: .zero)
        XCTAssertTrue(fingers.end(4))
    }

    func testSafeAreasAndBothHands() {
        let pads = [
            DeckPadLayout(width: 320, height: 568, top: 20),
            DeckPadLayout(width: 390, height: 844, top: 59, bottom: 34),
            DeckPadLayout(width: 568, height: 320),
            DeckPadLayout(width: 852, height: 393, left: 59, right: 59, bottom: 21),
            DeckPadLayout(width: 1366, height: 1024, top: 24, bottom: 20),
            DeckPadLayout(width: 780, height: 242, bottom: 20),
        ]
        for pad in pads {
            for mode in DeckRaceTuning.Mode.allCases {
                for size in [75, 100, 135] {
                    for swapped in [false, true] {
                        let layout = DeckRaceLayout(pad, tuning: .init(mode: mode, size: size, swapped: swapped))
                        let frames = layout.frames
                        if mode == .off { XCTAssertTrue(frames.isEmpty); continue }
                        XCTAssertEqual(frames.count, 8)
                        let area = CGRect(x: 0, y: 350, width: pad.width, height: pad.height)
                        let rebuilt = DeckRaceLayout(pad, tuning: .init(mode: mode, size: size, swapped: swapped))
                        XCTAssertEqual(layout.obstacles(in: area), rebuilt.obstacles(in: area))
                        XCTAssertEqual(frames[.gas] == nil, mode == .easy)
                        XCTAssertEqual(frames[.secondBrake] == nil, mode == .standard)
                        XCTAssertEqual(frames[.brake]!.midX > pad.width / 2, swapped && mode == .standard)
                        for (key, rect) in frames {
                            XCTAssertEqual(layout.hit(.init(x: rect.midX, y: rect.midY)), key)
                            XCTAssertGreaterThanOrEqual(rect.minX, pad.left)
                            XCTAssertLessThanOrEqual(rect.maxX, pad.width - pad.right)
                            XCTAssertGreaterThanOrEqual(rect.minY, pad.top + 54 - 0.001)
                            XCTAssertLessThanOrEqual(rect.maxY, pad.height - pad.bottom + 0.001)
                            for (other, box) in frames where other != key {
                                XCTAssertFalse(rect.intersects(box), "\(pad) \(key) \(other)")
                            }
                        }
                    }
                }
            }
        }
    }
}
