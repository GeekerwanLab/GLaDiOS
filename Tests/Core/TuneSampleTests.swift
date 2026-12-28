// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class TuneSampleTests: XCTestCase {
    private func sample(_ fps: Int = 40, low: Double = 25) -> DeckTuneSample {
        DeckTuneSample(source: .session, seconds: 60, frames: UInt64(fps * 60), p99: 1000 / low,
                       p999: 90, worst: 130, stalls: 0, stallSeconds: 0, generated: 0, cap: 60,
                       thermal: 0, lowPower: false, peakMB: 4000, limitMB: 6000)
    }

    func testOnlyGuestIntervalsWithinSceneAndGeneratedFramesSeparate() {
        var scene = DeckTuneWindow(now: 10)
        scene.ingest(11)
        scene.ingest(12.9)
        scene.made(12.999)
        for index in 0...3000 {
            scene.ingest(13 + Double(index) / 60)
            scene.made(13 + Double(index) / 60)
        }
        let sample = scene.sample()
        XCTAssertEqual(sample.seconds, 45, accuracy: 0.02)
        XCTAssertEqual(sample.fps, 60, accuracy: 0.01)
        XCTAssertEqual(sample.low ?? 0, 60, accuracy: 0.01)
        XCTAssertEqual(sample.low01 ?? 0, 60, accuracy: 0.01)
        XCTAssertEqual(sample.generated, sample.frames + 1)
        XCTAssertEqual(sample.slices.count, 9)
        XCTAssertTrue(sample.slices.allSatisfy { abs($0 - 60) < 0.02 })
        XCTAssertNil(sample.exclusion)
        XCTAssertEqual(sample.stalls, 0)
    }

    func testTwoSecondGapsExcludedButHitchesAreKept() {
        var scene = DeckTuneWindow(now: 0)
        scene.ingest(3)
        scene.ingest(5)
        for index in 1...1800 {
            scene.ingest(5 + Double(index) / 40 + Double(index / 50) * 0.200)
        }
        let value = scene.sample()
        XCTAssertEqual(value.stalls, 1)
        XCTAssertEqual(value.stallSeconds, 2)
        XCTAssertEqual(value.worst, 2000)
        XCTAssertEqual(value.p99, 225, accuracy: 0.0001)
        XCTAssertLessThan(value.fps, 40)
        XCTAssertLessThan(value.low ?? 100, 5)
        XCTAssertNil(value.exclusion)
    }

    func testInterruptedDuplicateAndInsufficientFrames() {
        var scene = DeckTuneWindow(now: 0)
        scene.ingest(.nan)
        scene.ingest(4)
        scene.ingest(4.02)
        XCTAssertNil(scene.sample().low)
        XCTAssertNil(scene.sample().low01)
        XCTAssertNotNil(scene.sample().exclusion)
        scene.ingest(4.02)
        XCTAssertTrue(scene.interrupted)
        scene.ingest(50)
        XCTAssertEqual(scene.sample().frames, 1)
        var overrun = DeckTuneWindow(now: 0)
        for i in 0...DeckTuneWindow.maxIntervals + 1 { overrun.ingest(4 + Double(i) / 10000) }
        XCTAssertTrue(overrun.interrupted)
        XCTAssertEqual(overrun.sample().frames, UInt64(DeckTuneWindow.maxIntervals))
    }

    func testDifferentGoalsNeverMistakeExtraGeneratedFramesForSpeed() {
        let base = sample()
        let fast = sample(47, low: 24)
        let stable = sample(39, low: 29)
        XCTAssertEqual(DeckTuneGoal.speed.compare(fast, to: base), .improved)
        XCTAssertNotEqual(DeckTuneGoal.smooth.compare(fast, to: base), .improved)
        XCTAssertNotEqual(DeckTuneGoal.balanced.compare(fast, to: base), .improved)
        XCTAssertEqual(DeckTuneGoal.smooth.compare(stable, to: base), .improved)
        XCTAssertNotEqual(DeckTuneGoal.speed.compare(stable, to: base), .improved)
        XCTAssertEqual(DeckTuneGoal.balanced.compare(sample(42, low: 27), to: base), .improved)
        var generated = base
        generated.generated = 2400
        var more = base
        more.generated = 4800
        for goal in DeckTuneGoal.allCases {
            XCTAssertNotEqual(goal.compare(more, to: generated), .improved)
            XCTAssertNotEqual(goal.compare(generated, to: base), .improved)
        }
    }

    func testInvalidMeasurementsNeverDecide() {
        let base = sample()
        let edits: [(inout DeckTuneSample) -> Void] = [
            { $0.lowPower = true }, { $0.thermal = 2 }, { $0.interrupted = true },
            { $0.p99 = 0 }, { $0.p99 = .infinity }, { $0.seconds = .nan },
            { $0.frames = 0 }, { $0.seconds = 44.99 }, { $0.frames = 299 },
            { $0.stallSeconds = 16 }, { $0.worst = .infinity }, { $0.cap = 30 },
            { $0.source = .scene }, { $0.generated = 1 }, { $0.seconds = 121 }
        ]
        for edit in edits {
            var trial = sample(55, low: 34)
            edit(&trial)
            guard case .incomparable = DeckTuneGoal.speed.compare(trial, to: base) else {
                return XCTFail("invalid trial \(trial)")
            }
        }
    }

    func testRegressionsAndActionableDiagnostics() {
        let base = sample()
        var trial = sample(55, low: 35)
        trial.stallSeconds = 3
        for goal in DeckTuneGoal.allCases {
            guard case .reject = goal.compare(trial, to: base) else { return XCTFail("stall regression") }
        }
        trial.stallSeconds = 0
        trial.peakMB = 5500
        XCTAssertTrue(trial.memoryPressure)
        XCTAssertTrue(trial.advice.contains(deckText("内存", "memory")))
        XCTAssertNotEqual(DeckTuneGoal.speed.compare(trial, to: base), .improved)
        trial.peakMB = nil
        trial.gpu = 94
        XCTAssertTrue(trial.advice.contains("GPU"))
        trial.gpu = 55
        trial.busiestCore = 98
        XCTAssertTrue(trial.advice.contains(deckText("线程", "thread")))
        XCTAssertTrue(sample(59).nearCap)
        XCTAssertTrue(sample(59).advice.contains(deckText("帧率上限", "FPS cap")))
    }
}

final class TuneStoreTests: XCTestCase {
    private func temporary(_ body: (DeckTuneStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(DeckTuneStore(url: root.appendingPathComponent("game.performance.json")))
    }
    private var profile: DeckTuneProfile {
        DeckTuneProfile(fingerprint: "fingerprint", resolution: "1280x720", bits: 64, processors: 6,
                        api: "Direct3D 11", keys: ["env.NOT_EXPORTED"], cpuOverride: false)
    }

    func testAtomicEditsLateResultsAndReset() throws {
        try temporary { store in
            XCTAssertEqual(try store.load(), DeckTuneSearch())
            let first = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            let next = try store.change(.toggle, expecting: first.id)
            XCTAssertThrowsError(try store.change(.toggle, expecting: first.id))
            XCTAssertNil(try store.finish(first, sample: nil, played: false, compatible: true, verified: false))
            XCTAssertEqual(try store.load(), next)
            let trial = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            try store.reset()
            XCTAssertNil(try store.finish(trial, sample: nil, played: false, compatible: true, verified: false))
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        }
    }

    func testTicketCanOnlyBeConsumedOnceAndReportsOmitInputs() throws {
        try temporary { store in
            let first = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            XCTAssertNotNil(try store.finish(first, sample: nil, played: false, compatible: true, verified: false))
            XCTAssertNil(try store.finish(first, sample: nil, played: true, compatible: true, verified: true))
            let state = try store.load()
            XCTAssertEqual(state.history.count, 1)
            XCTAssertFalse(state.report(ask: false).contains("fingerprint"))
            XCTAssertFalse(try String(contentsOf: store.url, encoding: .utf8).contains("env.NOT_EXPORTED"))
            let next = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            try store.cancel(first.id)
            XCTAssertEqual(try store.load().revision, next.id)
            try store.cancel(next.id)
            XCTAssertNotEqual(try store.load().revision, next.id)
        }
    }

    func testPreparationOnlyCommitsAtHandoffAndCannotReplaceANewerRun() throws {
        try temporary { store in
            let first = try store.prepare(profile, ask: false, repair: false, blocked: nil)
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
            let value = DeckTuneSample(source: .session, seconds: 60, frames: 2400, p99: 40,
                                       worst: 120, stalls: 0, stallSeconds: 0, generated: 0,
                                       thermal: 0, lowPower: false)
            try store.finish(first.begin(), sample: value, played: true, compatible: true, verified: true)
            let base = try store.load()
            let enabled = try store.change(.toggle, expecting: base.revision)
            let approved = try store.change(.select(.park), expecting: enabled.revision)
            let stale = try store.prepare(profile, ask: true, repair: false, blocked: nil)
            let next = try store.prepare(profile, ask: true, repair: false, blocked: nil)
            XCTAssertEqual(stale.run.trial, .park)
            XCTAssertEqual(try store.load(), approved)
            let current = try next.begin()
            XCTAssertEqual(current.trial, .park)
            XCTAssertThrowsError(try stale.begin())
            XCTAssertThrowsError(try next.begin())
            try store.cancel(stale.run.id, lostLog: true)
            let active = try store.load()
            XCTAssertEqual(active.inFlight, current.id)
            XCTAssertNil(active.approved)
            XCTAssertTrue(active.enabled)
            try store.cancel(current.id)
            let cancelled = try store.prepare(profile, ask: false, repair: false, blocked: nil)
            let changed = try store.change(.hold, expecting: store.load().revision)
            XCTAssertThrowsError(try cancelled.begin())
            XCTAssertEqual(try store.load(), changed)
            let reset = try store.prepare(profile, ask: false, repair: false, blocked: nil)
            try store.reset()
            XCTAssertThrowsError(try reset.begin())
            XCTAssertEqual(try store.load(), DeckTuneSearch())
        }
    }

    func testOrphanedMarkerIsEditableButCurrentTrialRemainsProtected() throws {
        try temporary { store in
            var legacy = DeckTuneSearch()
            legacy.revision = UUID()
            legacy.inFlight = UUID()
            try JSONEncoder().encode(legacy).write(to: store.url)
            let fixed = try store.load()
            XCTAssertNil(fixed.inFlight)
            XCTAssertFalse(fixed.enabled)
            XCTAssertTrue(try store.change(.toggle, expecting: fixed.revision).enabled)

            let base = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            let value = DeckTuneSample(source: .session, seconds: 60, frames: 2400, p99: 40,
                                       worst: 120, stalls: 0, stallSeconds: 0, generated: 0,
                                       thermal: 0, lowPower: false)
            try store.finish(base, sample: value, played: true, compatible: true, verified: true)
            let trial = try store.prepare(profile, ask: false, repair: false, blocked: nil).begin()
            XCTAssertNotNil(trial.trial)
            try store.cancel(base.id, lostLog: true)
            XCTAssertEqual(try store.load().inFlight, trial.id)
            XCTAssertThrowsError(try store.change(.restart, expecting: trial.id))
            try store.cancel(trial.id, lostLog: true)
            let stopped = try store.load()
            XCTAssertFalse(stopped.enabled)
            XCTAssertNil(stopped.inFlight)
            XCTAssertNil(try store.finish(trial, sample: value, played: true, compatible: true, verified: true))
            XCTAssertEqual(try store.load(), stopped)
        }
    }

    func testInvalidAndLinkedFilesFailClosed() throws {
        try temporary { store in
            try Data("bad".utf8).write(to: store.url)
            XCTAssertThrowsError(try store.prepare(profile, ask: false, repair: false, blocked: nil))
            XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "bad")
            try Data(repeating: 0, count: 256 * 1024).write(to: store.url)
            XCTAssertThrowsError(try store.load())
            try store.reset()
            let other = store.url.appendingPathExtension("another")
            try JSONEncoder().encode(DeckTuneSearch()).write(to: other)
            try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: other)
            XCTAssertThrowsError(try store.load())
            try store.reset()
            XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
            try FileManager.default.createDirectory(at: store.url, withIntermediateDirectories: false)
            XCTAssertThrowsError(try store.reset())
            XCTAssertTrue(FileManager.default.fileExists(atPath: store.url.path))
        }
    }
}
