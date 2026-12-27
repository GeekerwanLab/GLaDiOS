// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class SwipeStopTests: XCTestCase {
    func testFasterSamplingMovesWakeupToEarlierDeadline() throws {
        var motion = DeckStickMotion(start: .zero, time: 0, diameter: 96, right: true, tuning: .init(mode: .swipe))
        var stop = DeckSwipeStop()
        let first = 1.0 / 30
        motion.move(to: CGPoint(x: 15, y: 0), time: first)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        let original = try XCTUnwrap(stop.wakeup)

        motion.move(to: CGPoint(x: 19, y: 0), time: first + 1.0 / 120)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        let earlier = try XCTUnwrap(stop.wakeup)
        XCTAssertLessThan(earlier, original)
        XCTAssertEqual(earlier, first + 1.0 / 120 + 0.024, accuracy: 1e-12)
        XCTAssertFalse(motion.expire(at: earlier.nextDown))
        XCTAssertGreaterThan(motion.output.x, 0)
        XCTAssertTrue(motion.expire(at: earlier))
        XCTAssertEqual(motion.output, .zero)
    }

    func testLaterDeadlineReusesWakeupAndRechecksMotion() throws {
        var motion = DeckStickMotion(start: .zero, time: 0, diameter: 96, right: true, tuning: .init(mode: .swipe))
        var stop = DeckSwipeStop()
        motion.move(to: CGPoint(x: 5, y: 0), time: 0.010)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        let first = try XCTUnwrap(stop.wakeup)
        XCTAssertFalse(stop.update(deadline: first))
        motion.move(to: CGPoint(x: 10, y: 0), time: 0.020)
        XCTAssertFalse(stop.update(deadline: motion.deadline))
        XCTAssertEqual(stop.wakeup, first)

        XCTAssertTrue(stop.update(deadline: nil))
        XCTAssertFalse(motion.expire(at: first))
        XCTAssertGreaterThan(motion.output.x, 0)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        let later = try XCTUnwrap(stop.wakeup)
        XCTAssertGreaterThan(later, first)
        XCTAssertTrue(motion.expire(at: later))
        XCTAssertEqual(motion.output, .zero)
    }

    func testRestBeforeCallbackClearsPendingWakeup() throws {
        var motion = DeckStickMotion(start: .zero, time: 0, diameter: 96, right: true, tuning: .init(mode: .swipe))
        var stop = DeckSwipeStop()
        let point = CGPoint(x: 5, y: 0)
        motion.move(to: point, time: 0.010)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        let deadline = try XCTUnwrap(stop.wakeup)
        motion.move(to: point, time: deadline)
        XCTAssertEqual(motion.output, .zero)
        XCTAssertTrue(stop.update(deadline: motion.deadline))
        XCTAssertNil(stop.wakeup)
    }

    func testCancellationAllowsFreshWakeup() {
        var stop = DeckSwipeStop()
        XCTAssertFalse(stop.update(deadline: nil))
        XCTAssertTrue(stop.update(deadline: 0.050))
        XCTAssertTrue(stop.update(deadline: nil))
        XCTAssertNil(stop.wakeup)
        XCTAssertFalse(stop.update(deadline: nil))
        XCTAssertTrue(stop.update(deadline: 0.080))
        XCTAssertEqual(stop.wakeup, 0.080)
    }
}
