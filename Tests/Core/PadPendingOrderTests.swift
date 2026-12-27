// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class PadPendingOrderTests: XCTestCase {
    private final class Profile {}
    private final class Device: Equatable {
        var profile: Profile? = Profile()
        static func == (lhs: Device, rhs: Device) -> Bool { lhs === rhs }
    }
    private typealias Roster = DeckPadRoster<Device, Profile>

    private func pendingPair(_ a: Device, _ b: Device) -> Roster {
        var roster = Roster()
        _ = roster.reconcile([], joining: a, now: 0, profile: \.profile)
        let pair = roster.reconcile([], joining: b, now: 0.1, profile: \.profile)
        XCTAssertEqual(pair?.map(\.device), [a, b])
        return roster
    }

    func testRepeatedJoinRefreshesDeadlineWithoutChangingOrder() {
        let a = Device(), b = Device()
        var roster = pendingPair(a, b)
        XCTAssertNil(roster.reconcile([], joining: a, now: 0.5, profile: \.profile))
        XCTAssertNil(roster.reconcile([b], now: 1, profile: \.profile))
        XCTAssertNil(roster.reconcile([a, b], now: 1.1, profile: \.profile))
    }

    func testSecondPadConfirmedFirstKeepsOrderUntilListIsComplete() {
        let a = Device(), b = Device()
        var roster = pendingPair(a, b)
        XCTAssertNil(roster.reconcile([b], now: 0.2, profile: \.profile))
        a.profile = Profile()
        let updated = roster.reconcile([b, b], now: 0.3, profile: \.profile)
        XCTAssertEqual(updated?.map(\.device), [a, b])
        XCTAssertTrue(updated?.first?.profile === a.profile)
        let complete = roster.reconcile([b, a], now: 0.4, profile: \.profile)
        XCTAssertEqual(complete?.map(\.device), [b, a])
    }

    func testNewAndReturningPadsFollowSurvivorsWhileFirstJoinIsPending() {
        let a = Device(), b = Device(), c = Device()
        var roster = pendingPair(a, b)
        XCTAssertNil(roster.reconcile([b], now: 0.2, profile: \.profile))
        let added = roster.reconcile([c, b], joining: c, now: 0.3, profile: \.profile)
        XCTAssertEqual(added?.map(\.device), [a, b, c])
        let removed = roster.reconcile([c], now: 0.4, profile: \.profile)
        XCTAssertEqual(removed?.map(\.device), [a, c])
        let back = roster.reconcile([b, c], joining: b, now: 0.5, profile: \.profile)
        XCTAssertEqual(back?.map(\.device), [a, c, b])
        let left = roster.reconcile([b, c], leaving: c, now: 0.6, profile: \.profile)
        XCTAssertEqual(left?.map(\.device), [a, b])
        let rejoined = roster.reconcile([b, c], joining: c, now: 0.7, profile: \.profile)
        XCTAssertEqual(rejoined?.map(\.device), [a, b, c])
    }

    func testExpiryAndOppositeEventRestoreListOrderDespitePendingLeave() {
        let a = Device(), b = Device(), c = Device()
        var roster = pendingPair(a, b)
        let added = roster.reconcile([b], joining: c, now: 0.25, profile: \.profile)
        XCTAssertEqual(added?.map(\.device), [a, b, c])
        let expired = roster.reconcile([b], now: 1, profile: \.profile)
        XCTAssertEqual(expired?.map(\.device), [b, c])
        let left = roster.reconcile([a, b, c], leaving: c, now: 1.1, profile: \.profile)
        XCTAssertEqual(left?.map(\.device), [a, b])
    }
}
