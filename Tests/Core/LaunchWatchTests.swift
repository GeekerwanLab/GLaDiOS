// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

@MainActor final class LaunchWatchTests: XCTestCase {
    private func snapshot(_ state: String, fit: String = "room") -> Data {
        let text = "edition=1023-local-test\nstate=\(state)\nfit=\(fit)\nheldMiB=708\nreleased=true\n"
            + "afterWindowMiB=708\nafterHighMiB=280\nafterLowMiB=624\nstagedMiB=480\nupperHoldMiB=280\n"
            + "pbzFit=\(fit)\npbzHeldMiB=480\npbzStagedMiB=624\npbzLowerMiB=624\npbzUpperMiB=524\npbzLeadMiB=272"
        return Data(text.utf8)
    }

    func testReadsBothEndsOfWindowAndHidesUnfinishedMeasurement() async {
        for id in [2358720, DeckPoolLayout.phantomID] {
            for (ready, end) in [(0, 0), (2600, 2700), (2700, 2700), (2800, 3000),
                                 (3000, 3000), (3100, 3000), (Int.max, 3000)] {
                let watch = DeckLaunchWatchState()
                var time = 0, reads: [Int] = []
                await watch.refresh(.init(steamID: id, active: true), read: {
                    reads.append(time)
                    return snapshot(time >= ready ? "ready" : "starting")
                }, sleep: { delay in
                    XCTAssertEqual(delay, .milliseconds(300))
                    XCTAssertEqual(watch.profile(for: id).image, .measuring)
                    time += 300
                })
                XCTAssertEqual(time, end)
                XCTAssertEqual(reads, Array(stride(from: 0, through: end, by: 300)))
                let result = watch.profile(for: id)
                XCTAssertEqual(result.image, ready <= end ? .clear : .absent)
                XCTAssertEqual(result.tested, ready <= end)
                if ready > end { XCTAssertNil(result.message) }
            }
        }
    }

    func testForegroundRetriesOnlyUnfinishedGameAndChangingIDRefreshes() async {
        let watch = DeckLaunchWatchState()
        let first = 2358720, second = DeckPoolLayout.phantomID
        var reads = 0
        func refresh(_ id: Int, active: Bool, data: Data) async {
            await watch.refresh(.init(steamID: id, active: active), read: {
                reads += 1
                return data
            }, sleep: { _ in })
        }
        let starting = snapshot("starting"), ready = snapshot("ready"), busy = snapshot("ready", fit: "blocked")
        await refresh(first, active: true, data: starting)
        await refresh(first, active: false, data: ready)
        XCTAssertEqual(reads, 11)
        await refresh(first, active: true, data: ready)
        XCTAssertEqual(reads, 12)
        XCTAssertTrue(watch.profile(for: first).tested)
        XCTAssertNil(watch.profile(for: second).message)
        await refresh(first, active: false, data: busy)
        await refresh(first, active: true, data: busy)
        XCTAssertEqual(reads, 12)
        XCTAssertTrue(watch.profile(for: first).tested)
        await refresh(second, active: true, data: busy)
        await refresh(second, active: false, data: ready)
        await refresh(second, active: true, data: ready)
        XCTAssertEqual(reads, 13)
        XCTAssertEqual(watch.profile(for: second).image, .busy)
        XCTAssertTrue(watch.profile(for: second).phantom)
    }

    func testCancellationStopsBeforeNextReadAndAllowsRetry() async {
        let watch = DeckLaunchWatchState()
        let request = DeckLaunchWatchState.Request(steamID: 2358720, active: true)
        var reads = 0
        let task = Task {
            await watch.refresh(request, read: {
                reads += 1
                return self.snapshot("starting")
            }, sleep: { _ in
                if reads == 2 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await task.value
        XCTAssertEqual(reads, 2)
        XCTAssertNil(watch.profile(for: request.steamID).message)
        await watch.refresh(request, read: { snapshot("ready") }, sleep: { _ in XCTFail() })
        XCTAssertTrue(watch.profile(for: request.steamID).tested)
    }

    func testSwitchDuringWaitDiscardsOldRead() async {
        let watch = DeckLaunchWatchState()
        let first = DeckLaunchWatchState.Request(steamID: 2358720, active: true)
        let second = DeckLaunchWatchState.Request(steamID: DeckPoolLayout.phantomID, active: true)
        var reads = 0
        await watch.refresh(first, read: {
            reads += 1
            return snapshot(reads == 1 ? "starting" : "ready")
        }, sleep: { _ in
            await watch.refresh(second, read: { snapshot("ready", fit: "blocked") }, sleep: { _ in XCTFail() })
        })
        XCTAssertEqual(reads, 1)
        XCTAssertNil(watch.profile(for: first.steamID).message)
        XCTAssertEqual(watch.profile(for: second.steamID).image, .busy)
    }
}
