// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class StickTests: XCTestCase {
    private func magnitude(_ p: CGPoint) -> Double { hypot(p.x, p.y) }

    func testCurveIsRadialContinuousAndMonotoneThroughTheRim() {
        for precision in [0, 70, 100] {
            for compensation in [0, 16, 30] {
                let p = DeckStickTuning(precision: precision, compensation: compensation)
                var last = 0.0
                for i in 0...1100 {
                    let u = Double(i) / 1000
                    let r = p.response(CGPoint(x: -u * 0.6, y: u * 0.8))
                    let v = magnitude(r)
                    XCTAssertGreaterThanOrEqual(v, last - 1e-12)
                    XCTAssertLessThanOrEqual(v - last, 0.005)
                    XCTAssertLessThanOrEqual(v, 1.000001)
                    XCTAssertEqual(r.x * 4, -r.y * 3, accuracy: 1e-12)
                    if u <= 0.04 { XCTAssertEqual(v, 0, accuracy: 1e-12) }
                    if u >= 1 { XCTAssertEqual(v, 1, accuracy: 1e-12) }
                    last = v
                }
            }
        }
    }

    func testFineAdjustmentDoesNotCostTopSpeed() {
        let normal = DeckStickTuning()
        let fine = DeckStickTuning(precision: 100)
        for x in [0.1, 0.3, 0.5, 0.9] {
            let p = CGPoint(x: x, y: 0)
            XCTAssertLessThan(fine.response(p).x, normal.response(p).x)
            XCTAssertLessThan(normal.response(p, compensate: false).x, normal.response(p).x)
        }
        XCTAssertLessThan(normal.response(CGPoint(x: 0.5, y: 0)).x, 0.46)
        XCTAssertEqual(fine.response(CGPoint(x: -1, y: 0)).x, -1, accuracy: 1e-10)
        XCTAssertEqual(normal.response(CGPoint(x: 1, y: 0)).x, 1, accuracy: 1e-10)
    }

    func testLandingAndHoldingAtEveryEdgeStartsNeutral() {
        for diameter in [16.0, 92.8, 120.64, 384] {
            for point in [CGPoint.zero, CGPoint(x: 1024, y: 768), CGPoint(x: -12, y: 24)] {
                var m = DeckStickMotion(start: point, time: 0, diameter: diameter, right: true, tuning: .init())
                XCTAssertEqual(m.output, .zero)
                XCTAssertTrue((27...54).contains(m.radius))
                m.move(to: CGPoint(x: point.x + 0.5, y: point.y - 0.4), time: 1, follow: true)
                XCTAssertEqual(m.output, .zero)
                m.move(to: CGPoint(x: point.x + m.radius, y: point.y), time: 2)
                XCTAssertEqual(m.output.x, 1, accuracy: 1e-9)
                XCTAssertNil(m.deadline)
                XCTAssertFalse(m.expire(at: 10))
                m.move(to: point, time: 11)
                XCTAssertEqual(m.output, .zero)
            }
        }
    }

    func testLeftStickIsIndependentOfRightHandSettings() {
        let p = DeckStickTuning(mode: .swipe, sensitivity: 180, vertical: 50,
                                precision: 100, deadZone: 15, compensation: 30, invertY: true)
        var m = DeckStickMotion(start: .zero, time: 0, diameter: 100, right: false, tuning: p)
        m.move(to: CGPoint(x: 7, y: -14), time: 0.01)
        XCTAssertEqual(m.output.x, 0.2, accuracy: 1e-10)
        XCTAssertEqual(m.output.y, -0.4, accuracy: 1e-10)
        XCTAssertNil(m.deadline)
        m.move(to: CGPoint(x: 60, y: 80), time: 0.02)
        XCTAssertEqual(m.output.x, 0.6, accuracy: 1e-10)
        XCTAssertEqual(m.output.y, 0.8, accuracy: 1e-10)
    }

    func testFollowConsumesOvershootAndReversesWithoutExtraTravel() {
        var m = DeckStickMotion(start: .zero, time: 0, diameter: 100, right: true, tuning: .init())
        m.move(to: CGPoint(x: 200, y: 0), time: 1, follow: true)
        XCTAssertEqual(m.origin.x, 200 - m.radius, accuracy: 1e-10)
        m.move(to: m.origin, time: 2, follow: true)
        XCTAssertEqual(m.output, .zero)
        m.move(to: CGPoint(x: 100, y: 0), time: 3, follow: true)
        XCTAssertEqual(m.output.x, -1, accuracy: 1e-10)
    }

    func testSwipeVelocityAcrossFrameRatesAndFingerRest() {
        for rate in [30.0, 60, 80, 90, 120, 240] {
            for speed in [75.0, 185, 460, 1250] {
                let p = DeckStickTuning(mode: .swipe)
                var m = DeckStickMotion(start: .zero, time: 0, diameter: 108, right: true, tuning: p)
                for frame in 1...Int(rate) {
                    let t = Double(frame) / rate
                    m.move(to: CGPoint(x: speed * t, y: 0), time: t)
                }
                XCTAssertEqual(m.output.x, p.response(CGPoint(x: speed / 460, y: 0)).x, accuracy: 0.0001)
                XCTAssertFalse(m.expire(at: 1.015))
                XCTAssertTrue(m.expire(at: 1.051))
                XCTAssertEqual(m.output, .zero)
                XCTAssertFalse(m.expire(at: 2))
            }
        }
    }

    func testSwipeReversalIsImmediateAndOldTimeoutCannotInterruptIt() throws {
        var m = DeckStickMotion(start: .zero, time: 5, diameter: 96, right: true, tuning: .init(mode: .swipe))
        m.move(to: CGPoint(x: 14, y: 0), time: 5.01)
        XCTAssertGreaterThan(m.output.x, 0.99)
        let deadline = try XCTUnwrap(m.deadline)
        m.move(to: CGPoint(x: 12, y: 0), time: 5.02)
        XCTAssertLessThan(m.output.x, 0)
        XCTAssertFalse(m.expire(at: deadline))
        XCTAssertLessThan(m.output.x, 0)
        XCTAssertTrue(m.expire(at: 5.1))
        m.move(to: CGPoint(x: 12.4, y: 0), time: 9)
        XCTAssertEqual(m.output, .zero)
        m.move(to: CGPoint(x: 28, y: 0), time: 9.01)
        XCTAssertGreaterThan(m.output.x, 0.99)
    }

    func testSensitivityVerticalInvertAndInvalidData() throws {
        let p = DeckStickTuning(mode: .stick, sensitivity: 999, vertical: -12,
                                precision: -3, deadZone: -15, compensation: 301, invertY: true).sanitized
        XCTAssertEqual(p, DeckStickTuning(sensitivity: 180, vertical: 50, precision: 0,
                                          deadZone: 0, compensation: 30, invertY: true))
        XCTAssertEqual(try JSONDecoder().decode(DeckStickTuning.self, from: JSONEncoder().encode(p)), p)
        var m = DeckStickMotion(start: .zero, time: 0, diameter: 100, right: true, tuning: p, compensate: false)
        m.move(to: CGPoint(x: 0, y: 10), time: 0.1)
        XCTAssertEqual(m.output.y, -5 / m.radius, accuracy: 1e-10)
        m.move(to: CGPoint(x: CGFloat.nan, y: 0), time: 0.2)
        XCTAssertEqual(m.output, .zero)
        XCTAssertEqual(p.response(CGPoint(x: CGFloat.infinity, y: 0)), .zero)
    }

    func testDefaultOnPhoneAndTabletComparedAtEqualFingerTravel() {
        for d in [92.8, 120.64] {
            let oldThrow = d * 0.35
            var m = DeckStickMotion(start: .zero, time: 0, diameter: d, right: true, tuning: .init())
            m.move(to: CGPoint(x: oldThrow * 0.1, y: 0), time: 0.1)
            XCTAssertLessThan(m.output.x, 0.075)
            m.move(to: CGPoint(x: oldThrow * 0.25, y: 0), time: 0.2)
            // Clear a game's 8689/32767 dead zone in less travel than before.
            XCTAssertGreaterThan(m.output.x * 32767, 8689)
            m.move(to: CGPoint(x: oldThrow * 0.5, y: 0), time: 0.3)
            XCTAssertLessThan(m.output.x, 0.47)
            m.move(to: CGPoint(x: oldThrow, y: 0), time: 0.4)
            XCTAssertEqual(m.output.x, 1, accuracy: 1e-10)
        }
    }

    func testTremorIsIgnoredButDeliberateSlowTravelAccumulates() {
        var m = DeckStickMotion(start: .zero, time: 0, diameter: 100, right: true, tuning: .init())
        m.move(to: CGPoint(x: 8, y: -0.2), time: 1)
        let position = m.output
        for i in 1...40 {
            m.move(to: CGPoint(x: i.isMultiple(of: 2) ? 7.85 : 8.15, y: -0.2), time: 1 + Double(i) / 120)
            XCTAssertEqual(m.output, position)
        }
        for i in 1...4 { m.move(to: CGPoint(x: 8 + Double(i) * 0.09, y: -0.2), time: 2 + Double(i) / 120) }
        XCTAssertGreaterThan(m.output.x, position.x)
        m.move(to: .zero, time: 3)
        XCTAssertEqual(m.output, .zero)
    }

    func testGateCancelsContactsAndNeverResurrectsOldFingers() {
        var gate = DeckTouchGate<Int>()
        XCTAssertTrue(gate.begin(1))
        XCTAssertTrue(gate.begin(2))
        XCTAssertTrue(gate.setLocked(true))
        XCTAssertFalse(gate.setLocked(true))
        XCTAssertTrue(gate.accepted.isEmpty)
        XCTAssertFalse(gate.begin(3))
        XCTAssertFalse(gate.finish(1))
        XCTAssertFalse(gate.setLocked(false))
        XCTAssertTrue(gate.begin(4))
        XCTAssertFalse(gate.finish(2))
        XCTAssertFalse(gate.finish(3))
        XCTAssertEqual(gate.accepted, [4])
        XCTAssertTrue(gate.finish(4))
        XCTAssertFalse(gate.finish(4))
        XCTAssertTrue(gate.begin(1))
    }
}
