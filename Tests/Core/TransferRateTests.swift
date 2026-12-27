// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class TransferRateTests: XCTestCase {
    private func rate(_ value: Double, done: Int64 = 20, total: Int64 = 100,
                      paused: Bool = false, failed: Bool = false) -> Double {
        DeckBandwidth.transferRate(value, done: done, total: total, paused: paused, failed: failed)
    }

    func testShortcutSkipsIdleJobsAndKeepsTheFirstContributor() {
        let active = rate(4)
        for idle in [rate(5, paused: true), rate(5, failed: true), rate(7, done: 100)] {
            XCTAssertEqual(idle + active, 4)
            XCTAssertEqual(DeckBandwidth.shortcut(in: [idle, active]) { $0 }, 4)
        }
        XCTAssertEqual(DeckBandwidth.shortcut(in: [active, 8]) { $0 }, 4)
    }

    func testShortcutFallsBackToQueueOrder() {
        XCTAssertEqual(DeckBandwidth.shortcut(in: ["A", "B"]) { _ in 0 }, "A")
        XCTAssertNil(DeckBandwidth.shortcut(in: [Double]()) { $0 })
    }

    func testRateBoundaries() {
        XCTAssertEqual(rate(7, done: 101, total: 100), 0)
        XCTAssertEqual(rate(4, done: .max - 1, total: .max), 4)
        XCTAssertEqual(rate(3, done: 0, total: 0), 3)
        XCTAssertEqual(rate(3, done: 20, total: -1), 3)
        let invalid: [Double] = [.nan, .infinity, -.infinity, 0, -1]
        for value in invalid {
            XCTAssertEqual(rate(value), 0)
        }
    }
}
