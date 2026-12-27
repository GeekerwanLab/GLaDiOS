// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class SteamCheckpointTests: XCTestCase {
    private let start: UInt64 = 1 << 30
    private let step: UInt64 = 64 << 20
    private let waits: [UInt64] = [2, 5, 12]
    private let lost = URLError(.networkConnectionLost)
    private let refresh = DeckSteamRecovery.RefreshServers()

    func testRefreshAt64MiBRestoresRetriesEvenWhenInstallClearsProgress() {
        let checkpoint = start + step
        for used in [1, 3] {
            var retry = DeckSteamRecovery()
            for wait in waits.prefix(used) {
                XCTAssertEqual(retry.delay(for: lost, received: start), wait)
            }
            XCTAssertEqual(retry.delay(for: refresh, received: checkpoint), 2)
            for snapshot in [0, checkpoint] {
                var next = retry
                let delays = (0..<4).map { _ in next.delay(for: lost, received: snapshot) }
                XCTAssertEqual(delays, [2, 5, 12, nil], "used=\(used), snapshot=\(snapshot)")
            }
        }
    }

    func testRefreshOneByteShortPreservesFailuresAndOriginalCheckpoint() {
        var retry = DeckSteamRecovery()
        XCTAssertEqual(retry.delay(for: lost, received: start), 2)
        XCTAssertEqual(retry.delay(for: refresh, received: start + step - 1), 2)
        XCTAssertEqual(retry.delay(for: lost, received: 0), 5)
        XCTAssertEqual(retry.delay(for: lost, received: start + step - 1), 12)
        XCTAssertNil(retry.delay(for: lost, received: 0))
        XCTAssertEqual(retry.delay(for: lost, received: start + step), 2)
    }

    func testRollbackAndReplayCannotReuseRefreshProgress() {
        var retry = DeckSteamRecovery()
        let checkpoint = start + step
        XCTAssertEqual(retry.delay(for: lost, received: start), 2)
        XCTAssertEqual(retry.delay(for: refresh, received: checkpoint), 2)
        XCTAssertEqual(retry.delay(for: lost, received: 0), 2)
        XCTAssertEqual(retry.delay(for: refresh, received: start), 2)
        XCTAssertEqual(retry.delay(for: lost, received: checkpoint), 5)
        XCTAssertEqual(retry.delay(for: refresh, received: checkpoint), 2)
        XCTAssertEqual(retry.delay(for: lost, received: 0), 12)
        XCTAssertNil(retry.delay(for: lost, received: checkpoint))
    }

    func testRejectedEventsCannotUnlockRetriesOrAdvanceCheckpoint() {
        var retry = DeckSteamRecovery()
        for _ in 0..<3 {
            XCTAssertEqual(retry.delay(for: refresh, received: start), 2)
        }
        XCTAssertFalse(retry.canRefresh)
        for wait in waits {
            XCTAssertEqual(retry.delay(for: lost, received: start), wait)
        }
        let rejected: [Error] = [refresh, URLError(.cancelled), CocoaError(.fileWriteOutOfSpace)]
        for error in rejected {
            XCTAssertNil(retry.delay(for: error, received: start + step))
            XCTAssertNil(retry.delay(for: lost, received: 0))
        }
        // Only the three refreshes and three retries have used the shared budget.
        for index: UInt64 in 1...18 {
            XCTAssertEqual(retry.delay(for: lost, received: start + index * step), 2)
        }
        XCTAssertNil(retry.delay(for: lost, received: .max))
    }

    func testRefreshAtNewCheckpointStillCountsTowardTotalLimit() {
        var retry = DeckSteamRecovery()
        for index: UInt64 in 0..<23 {
            XCTAssertEqual(retry.delay(for: lost, received: start + index * step), 2)
        }
        XCTAssertTrue(retry.canRefresh)
        XCTAssertEqual(retry.delay(for: refresh, received: start + 23 * step), 2)
        XCTAssertFalse(retry.canRefresh)
        XCTAssertNil(retry.delay(for: lost, received: 0))
        XCTAssertNil(retry.delay(for: refresh, received: .max))
        XCTAssertNil(retry.delay(for: lost, received: .max))
    }
}
