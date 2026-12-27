// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class SwipeSpeedTests: XCTestCase {
    private let tuning = DeckStickTuning(mode: .swipe)

    private func swipe(at time: TimeInterval = 0) -> DeckStickMotion {
        DeckStickMotion(start: .zero, time: time, diameter: 96, right: true, tuning: tuning)
    }

    private let uptimes: [TimeInterval] = [0, 1, 10, 60, 100, 1_000, 3_600, 72_000, 100_000]

    private func around(_ boundary: TimeInterval) -> [TimeInterval] {
        // Two steps put the controls outside the endpoints' rounding uncertainty.
        let step = 2 * boundary.ulp
        return [boundary - step, boundary, boundary + step]
    }

    func testFlickUsesAccumulatedTravelThroughOneFrameAtAnyUptime() throws {
        for rate in [60, 90, 120] {
            let samples = rate / 30 - 1
            let drift = 0.2 * Double(samples)
            let jump = 360.0 / Double(rate)
            for start in uptimes {
                let boundary = start + 1.0 / 30
                for end in around(boundary) {
                    var motion = swipe(at: start)
                    for i in 1...samples {
                        motion.move(to: CGPoint(x: 0.2 * Double(i), y: 0), time: start + Double(i) / Double(rate))
                    }
                    motion.move(to: CGPoint(x: drift + jump, y: 0), time: end)
                    let flick = end > boundary
                    let previous = start + Double(samples) / Double(rate)
                    let speed = flick ? jump / (end - previous) : (drift + jump) / (end - start)
                    let expected = tuning.response(CGPoint(x: speed / 460, y: 0)).x
                    let hold = flick ? (rate == 60 ? 0.035 : 0.024) : 0.050
                    let context = "\(rate) Hz, start \(start), end \(end)"
                    XCTAssertEqual(motion.output.x, expected, accuracy: 1e-9, context)
                    XCTAssertEqual(try XCTUnwrap(motion.deadline), end + hold, accuracy: 1e-9, context)
                }
            }
        }
    }

    func testPauseKeepsFilteredTravelThroughFiftyMillisecondsAtAnyUptime() throws {
        for start in uptimes {
            let boundary = start + (0.01 + 0.050)
            for end in around(boundary) {
                var motion = swipe(at: start)
                motion.move(to: CGPoint(x: 0.95, y: 0), time: start + 0.01)
                motion.move(to: CGPoint(x: 1.25, y: 0), time: end)
                let context = "start \(start), end \(end)"
                if end > boundary {
                    XCTAssertEqual(motion.output, .zero, context)
                    XCTAssertNil(motion.deadline, context)
                } else {
                    XCTAssertGreaterThan(motion.output.x, 0, context)
                    XCTAssertEqual(try XCTUnwrap(motion.deadline), end + 0.050, accuracy: 1e-9, context)
                }
            }
        }
    }

    func testFilteredTravelHasNoSpeedSpikeAcrossSampleRates() {
        for rate in [30.0, 60, 120, 240] {
            for speed in [2.0, 12, 24, 75] {
                var motion = swipe()
                var peak = CGFloat.zero
                var starts = 0
                // At 2 pt/s even the sliding threshold takes longer than
                // the stop timeout. Cross the start threshold several times.
                for frame in 1...Int(3 * rate) {
                    let time = Double(frame) / rate
                    let resting = motion.deadline == nil
                    motion.move(to: CGPoint(x: speed * time, y: 0), time: time)
                    if resting, motion.deadline != nil { starts += 1 }
                    peak = max(peak, abs(motion.output.x))
                }
                if speed == 2 { XCTAssertGreaterThan(starts, 1) }
                let expected = tuning.response(CGPoint(x: speed / 460, y: 0)).x
                XCTAssertEqual(peak, expected, accuracy: 1e-9, "\(speed) pt/s at \(rate) Hz")
                XCTAssertEqual(motion.output.x, expected, accuracy: 1e-9)
            }
        }
    }

    func testFlickAfterContinuousDriftUsesItsOwnSpeedAndTimeout() throws {
        for (rate, hold) in [(30.0, 0.050), (60, 0.035), (120, 0.024), (240, 0.024)] {
            var motion = swipe()
            for frame in 1...Int(rate / 2) {
                let time = Double(frame) / rate
                motion.move(to: CGPoint(x: time, y: 0), time: time)
            }
            XCTAssertNil(motion.deadline)
            let time = 0.5 + 1 / rate
            motion.move(to: CGPoint(x: 0.5 + 360 / rate, y: 0), time: time)
            let expected = tuning.response(CGPoint(x: 360.0 / 460, y: 0)).x
            XCTAssertEqual(motion.output.x, expected, accuracy: 1e-9)
            XCTAssertEqual(try XCTUnwrap(motion.deadline), time + hold, accuracy: 1e-9)
        }
    }

    func testSingleSampleKeepsItsSpeedAcrossPauseBoundary() {
        let expected = tuning.response(CGPoint(x: 180.0 / 460, y: 0)).x
        for time in [0.0499, 0.0501] {
            var motion = swipe()
            motion.move(to: CGPoint(x: 6, y: 0), time: time)
            XCTAssertEqual(motion.output.x, expected, accuracy: 1e-9)
        }
    }

    func testReverseFlickClearsThresholdDespiteOpposingDrift() throws {
        for hz in [30, 60, 90, 120, 240] {
            var motion = swipe()
            for step in 1...(hz / 2) {
                let time = Double(step) / Double(hz)
                motion.move(to: CGPoint(x: 2 * time, y: 0), time: time)
            }
            XCTAssertNil(motion.deadline)
            var direct = swipe(at: 0.5)
            for step in 1...2 {
                let time = 0.5 + Double(step) / Double(hz)
                motion.move(to: CGPoint(x: -Double(step), y: 0), time: time)
                direct.move(to: CGPoint(x: -Double(step + 1), y: 0), time: time)
                XCTAssertLessThan(motion.output.x, 0)
                XCTAssertEqual(motion.output.x, direct.output.x, accuracy: 1e-9)
                XCTAssertEqual(try XCTUnwrap(motion.deadline), try XCTUnwrap(direct.deadline), accuracy: 1e-9)
            }
        }
    }

    func testReversalUsesTheSelectedFlickDirection() {
        // The last step is nearly vertical. Earlier drift would flip its
        // horizontal component and choose the wrong smoothing direction.
        for drift in [-0.1, 0.1] {
            var motion = swipe()
            motion.move(to: CGPoint(x: 6, y: 0), time: 0.03)
            var direct = motion
            motion.move(to: CGPoint(x: 6 + drift, y: 0), time: 0.05)
            direct.move(to: CGPoint(x: 6, y: 0), time: 0.05)
            motion.move(to: CGPoint(x: 6 + drift / 2, y: 2), time: 0.07)
            direct.move(to: CGPoint(x: 6 - drift / 2, y: 2), time: 0.07)
            XCTAssertEqual(motion.output.x, direct.output.x, accuracy: 1e-9)
            XCTAssertEqual(motion.output.y, direct.output.y, accuracy: 1e-9)
        }
    }

    func testPauseDiscardsPendingTravelButKeepsFirstFlickAndReversal() throws {
        var motion = swipe()
        motion.move(to: CGPoint(x: 8, y: 0), time: 0.01)
        let old = try XCTUnwrap(motion.deadline)
        motion.move(to: CGPoint(x: 8.1, y: 0), time: 0.02)
        XCTAssertEqual(motion.deadline, old)

        motion.move(to: CGPoint(x: 0.1, y: 0), time: 2)
        let expected = tuning.response(CGPoint(x: -240.0 / 460, y: 0)).x
        XCTAssertEqual(motion.output.x, expected, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(motion.deadline), 2.050, accuracy: 1e-9)
        motion.move(to: CGPoint(x: 2.1, y: 0), time: 2.01)
        XCTAssertGreaterThan(motion.output.x, 0)
        XCTAssertFalse(motion.expire(at: old))
        XCTAssertEqual(try XCTUnwrap(motion.deadline), 2.034, accuracy: 1e-9)
        XCTAssertTrue(motion.expire(at: 2.04))
        XCTAssertEqual(motion.output, .zero)
    }
}
