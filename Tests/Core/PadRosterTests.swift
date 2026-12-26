// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class PadRosterTests: XCTestCase {
    private final class Profile {}
    private final class Device { var profile: Profile? }
    private typealias Roster = DeckPadRoster<Device, Profile>

    func testNotificationCanRaceListAndProfile() {
        let pad = Device()
        var roster = Roster()
        XCTAssertNil(roster.reconcile([], profile: \.profile))
        let waiting = roster.reconcile([], joining: pad, profile: \.profile)
        XCTAssertTrue(waiting?.first?.device === pad)
        XCTAssertNil(waiting?.first?.profile)
        pad.profile = Profile()
        let ready = roster.reconcile([pad], profile: \.profile)
        XCTAssertTrue(ready?.first?.profile === pad.profile)
        XCTAssertNil(roster.reconcile([pad], joining: pad, profile: \.profile))
        XCTAssertEqual(roster.reconcile([pad], leaving: pad, profile: \.profile)?.count, 0)
        XCTAssertNil(roster.reconcile([], profile: \.profile))
        XCTAssertTrue(roster.reconcile([pad], profile: \.profile)?.first?.device === pad)
    }

    func testStaleListCannotCauseSpuriousDisconnectOrReconnect() {
        let pad = Device()
        pad.profile = Profile()
        var roster = Roster()
        XCTAssertEqual(roster.reconcile([], joining: pad, now: 0, profile: \.profile)?.count, 1)
        XCTAssertNil(roster.reconcile([], now: 0.12, profile: \.profile))
        XCTAssertNil(roster.reconcile([pad], now: 0.48, profile: \.profile))
        XCTAssertEqual(roster.reconcile([pad], leaving: pad, now: 1, profile: \.profile)?.count, 0)
        XCTAssertNil(roster.reconcile([pad], now: 1.12, profile: \.profile))
        XCTAssertNil(roster.reconcile([], now: 1.48, profile: \.profile))
        // After confirmation even a missing connect notification is recoverable.
        XCTAssertEqual(roster.reconcile([pad], now: 1.55, profile: \.profile)?.count, 1)
    }

    func testOppositeEventWinsImmediatelyAndUnconfirmedEventsExpire() {
        let a = Device(), b = Device()
        var roster = Roster()
        XCTAssertEqual(roster.reconcile([], joining: a, now: 0, profile: \.profile)?.count, 1)
        XCTAssertEqual(roster.reconcile([], joining: b, now: 0.01, profile: \.profile)?.count, 2)
        XCTAssertTrue(roster.reconcile([], leaving: a, now: 0.02, profile: \.profile)?.first?.device === b)
        b.profile = Profile()
        XCTAssertTrue(roster.reconcile([], now: 0.12, profile: \.profile)?.first?.profile === b.profile)
        XCTAssertEqual(roster.reconcile([], now: 1.5, profile: \.profile)?.count, 0)
        XCTAssertEqual(roster.reconcile([a], now: 2, profile: \.profile)?.count, 1)
        XCTAssertEqual(roster.reconcile([a], leaving: a, now: 2.1, profile: \.profile)?.count, 0)
        XCTAssertEqual(roster.reconcile([a], joining: a, now: 2.11, profile: \.profile)?.count, 1)
        XCTAssertEqual(roster.reconcile([a], leaving: a, now: 2.12, profile: \.profile)?.count, 0)
        XCTAssertEqual(roster.reconcile([a], now: 3.62, profile: \.profile)?.count, 1)
    }

    func testChangedProfilesMissingEventsAndDuplicates() {
        let a = Device(), b = Device()
        a.profile = Profile()
        b.profile = Profile()
        var roster = Roster()
        XCTAssertEqual(roster.reconcile([a,a,b], joining: b, profile: \.profile)?.count, 2)
        a.profile = Profile()
        let fresh = roster.reconcile([a,b], profile: \.profile)
        XCTAssertTrue(fresh?.first?.profile === a.profile)
        XCTAssertTrue(fresh?.last?.profile === b.profile)
        a.profile = nil
        XCTAssertEqual(roster.reconcile([a,b], profile: \.profile)?.compactMap(\.profile).count, 1)
        XCTAssertTrue(roster.reconcile([b], profile: \.profile)?.first?.device === b)
        XCTAssertNil(roster.reconcile([b], leaving: a, profile: \.profile))
        XCTAssertEqual(roster.reconcile([], profile: \.profile)?.count, 0)
    }

    func testLongUnchangedRunDoesNotRebindOrRetainReleasedPads() {
        var roster = Roster()
        weak var weakPad: Device?
        do {
            let a = Device()
            a.profile = Profile()
            weakPad = a
            XCTAssertNotNil(roster.reconcile([a], profile: \.profile))
            for _ in 0..<1_000 { XCTAssertNil(roster.reconcile([a], profile: \.profile)) }
        }
        XCTAssertNotNil(weakPad)
        _ = roster.reconcile([], profile: \.profile)
        XCTAssertNil(weakPad)
    }
}
