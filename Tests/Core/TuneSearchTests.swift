// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class TuneSearchTests: XCTestCase {
    private func profile(_ id: String = "game", api: String? = "Direct3D 12", bits: Int = 64,
                         cores: Int = 6, keys: Set<String> = [], cpu: Bool = false) -> DeckTuneProfile {
        var profile = DeckTuneProfile(fingerprint: id, resolution: "1280x720", bits: bits, processors: cores,
                                      api: api, keys: keys, cpuOverride: cpu)
        profile.observedDX12 = profile.detected == .dx12
        return profile
    }

    private func sample(_ fps: Double = 40, _ low: Double = 30, seconds: Double = 60) -> DeckTuneSample {
        DeckTuneSample(source: .session, seconds: seconds, frames: UInt64(fps * seconds), p99: 1000 / low,
                       p999: 66, worst: 102, stalls: 0, stallSeconds: 0, generated: 0, cap: 60,
                       thermal: 0, lowPower: false, peakMB: 3840, limitMB: 6144)
    }

    private func active(_ fresh: DeckTuneProfile? = nil) -> DeckTuneSearch {
        var search = DeckTuneSearch()
        let first = search.prepare(fresh ?? profile(), ask: false, repair: false)
        XCTAssertEqual(first.lines, [])
        XCTAssertEqual(search.finish(first, sample: sample(), played: true, compatible: true, verified: true)?.result, .baseline)
        XCTAssertFalse(search.enabled)
        search.change(.toggle)
        return search
    }

    @discardableResult private func run(_ search: inout DeckTuneSearch, _ value: DeckTuneSample?,
                                        verified: Bool = true, played: Bool = true,
                                        ask: Bool = false) throws -> DeckTuneEvent {
        let context = search.profile ?? profile()
        let ticket = search.prepare(context, ask: ask, repair: false)
        return try XCTUnwrap(search.finish(ticket, sample: value, played: played, compatible: true, verified: verified))
    }

    func testOnlyOneUnprovenChangeAndTwoImprovementsThenStack() throws {
        var search = active()
        let first = try run(&search, sample(47, 34))
        XCTAssertEqual(first.applied, [.submission])
        XCTAssertEqual(first.result, .pending)
        XCTAssertEqual(search.kept, [])
        XCTAssertEqual(search.reference, sample())
        let second = try run(&search, sample(45, 33))
        XCTAssertEqual(second.trial, .submission)
        XCTAssertEqual(second.result, .accepted)
        XCTAssertEqual(search.kept, [.submission])
        let third = try run(&search, sample(46, 34))
        XCTAssertEqual(third.applied, [.submission, .quiet])
        XCTAssertEqual(third.result, .rejected)
        XCTAssertEqual(third.reference, sample(45, 33))
        XCTAssertEqual(search.kept, [.submission])
        XCTAssertEqual(search.next, .helpers)
        search.change(.hold)
        XCTAssertEqual(try run(&search, sample()).applied, [.submission])
        search.change(.undo)
        XCTAssertTrue(search.kept.isEmpty)
        XCTAssertTrue(search.hold)
        XCTAssertEqual(search.reference, sample())
    }

    func testConfirmationCannotKeepARegressionOrBorrowAnEarlierWin() throws {
        var search = active()
        XCTAssertEqual(try run(&search, sample(50, 40)).result, .pending)
        XCTAssertEqual(try run(&search, sample(51, 26)).result, .rejected)
        XCTAssertEqual(search.reference, sample())
        XCTAssertEqual(try run(&search, sample(45, 34)).result, .pending)
        search.change(.select(.workers4))
        XCTAssertNil(search.confirmation)
        XCTAssertEqual(try run(&search, sample(46, 32)).result, .pending)
        search.change(.skip)
        XCTAssertNil(search.confirmation)
        XCTAssertFalse(search.candidates.contains(.workers4))
        XCTAssertTrue(search.kept.isEmpty)
    }

    func testApprovalIsBoundToOneOptionAndOneStart() throws {
        var search = active()
        XCTAssertEqual(try run(&search, sample(42, 30), ask: true).applied, [])
        search.change(.select(.workers4))
        XCTAssertEqual(try run(&search, sample(46, 33), ask: true).applied, [.workers4])
        XCTAssertEqual(try run(&search, sample(), ask: true).applied, [])
        XCTAssertTrue(search.nextStep(ask: true).contains(deckText("等待确认", "Awaiting confirmation")))
        search.change(.select(.workers4))
        XCTAssertEqual(try run(&search, sample(47, 36), ask: true).result, .accepted)
        XCTAssertEqual(try run(&search, sample(), ask: true).applied, [.workers4])
        search.change(.toggle)
        XCTAssertEqual(try run(&search, sample(), ask: false).applied, [])
        XCTAssertEqual(search.kept, [.workers4])
    }

    func testHardwareRendererAndProtectedKeys() {
        var api = profile(api: "Direct3D 11", bits: 32, cores: 4)
        XCTAssertEqual(api.supported, [.park, .helpers, .hints, .server])
        api = profile(api: "DX9", bits: 32)
        api.dxmt9 = true
        XCTAssertFalse(api.supported.contains(.mapping))
        api = profile(api: "DirectX 9")
        XCTAssertFalse(api.supported.contains(.mapping))
        api.dxmt9 = true
        XCTAssertTrue(api.supported.contains(.mapping))
        api = profile(api: "D3D12", cores: 10)
        api.observedDX12 = false
        XCTAssertEqual(api.supported, [.helpers, .hints, .server, .workers6, .workers4])
        XCTAssertFalse(active(api).candidates.contains(.submission))
        let blocked = profile(cores: 8, keys: ["env.MADEIRA_CPU_COUNT", "env.MADEIRA_ECO_NATIVE", "quiet-log"])
        XCTAssertEqual(active(blocked).candidates, [.submission, .hints, .server])
        XCTAssertFalse(active(profile(cpu: true)).candidates.contains(.workers4))
        XCTAssertFalse(active(profile(keys: ["cpu-count"])).candidates.contains(.workers4))
        XCTAssertFalse(active(profile(keys: ["ASYNC-SUBMIT"])).candidates.contains(.submission))
        for name in ["OpenGL", "Vulkan", "DXGI", "Direct3D 10", "D3D11x", "D3D120", ""] {
            XCTAssertEqual(profile(api: name).supported, [.helpers, .hints, .server, .workers4])
        }
    }

    func testQualityAndProcessorOptionsRemainExclusive() throws {
        let context = profile(cores: 8)
        var search = active(context)
        search.change(.select(.tessellation))
        XCTAssertNotEqual(search.next, .tessellation)
        search.change(.geometry)
        search.change(.select(.tessellation))
        try run(&search, sample(47, 35))
        try run(&search, sample(47, 35))
        search.change(.select(.workers6))
        try run(&search, sample(54, 39))
        try run(&search, sample(54, 39))
        XCTAssertEqual(search.kept, [.tessellation, .workers6])
        XCTAssertFalse(search.candidates.contains(.workers4))
        search.change(.geometry)
        XCTAssertFalse(search.allowTessellation)
        XCTAssertTrue(search.kept.isEmpty)
        XCTAssertFalse(search.candidates.contains(.tessellation))
        XCTAssertTrue(DeckTuneOption.allCases.allSatisfy { !DeckMetalBackend.requiresConfirmation(key: $0.key, value: $0.value) })
    }

    func testDoNotMixRepairFailureMissingEchoOrThermalRun() throws {
        var search = active()
        let repair = search.prepare(profile(), ask: false, repair: true)
        XCTAssertTrue(repair.lines.isEmpty)
        XCTAssertEqual(search.finish(repair, sample: sample(), played: true, compatible: true, verified: true)?.result, .skipped)
        let hot = search.prepare(profile(), ask: false, repair: false, blocked: "温度过高")
        XCTAssertTrue(hot.applied.isEmpty)
        XCTAssertEqual(search.finish(hot, sample: sample(), played: true, compatible: true, verified: true)?.result, .skipped)
        XCTAssertTrue(search.tried.isEmpty)
        let unverifiable = try run(&search, sample(58, 50), verified: false)
        XCTAssertEqual(unverifiable.result, .skipped)
        XCTAssertEqual(search.tried, [.submission])
        XCTAssertNil(unverifiable.delta)
        XCTAssertEqual(try run(&search, nil, played: false).result, .rejected)
        XCTAssertTrue(search.hold)
        XCTAssertEqual(try run(&search, sample()).applied, [])
    }

    func testFailedTrialRollsBackOnlyItAndFailedWinnerDisablesAll() throws {
        var search = active()
        try run(&search, sample(46, 35))
        try run(&search, sample(46, 35))
        XCTAssertEqual(try run(&search, nil, played: false).result, .rejected)
        XCTAssertEqual(search.kept, [.submission])
        XCTAssertTrue(search.hold)
        XCTAssertEqual(try run(&search, nil, played: false).result, .stopped)
        XCTAssertFalse(search.enabled)
        XCTAssertTrue(search.kept.isEmpty)
    }

    func testAutomaticBaselineChangePreservesOrdinaryPause() throws {
        var search = active()
        try run(&search, sample(46, 34))
        try run(&search, sample(46, 34))
        XCTAssertEqual(search.kept, [.submission])
        search.change(.hold)
        search = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(search))
        let fresh = DeckTuneProfile(fingerprint: "other build", resolution: "1280x720", bits: 64,
                                    processors: 6, api: "D3D12", keys: [], cpuOverride: false)
        var control = search.prepare(fresh, ask: false, repair: false)
        XCTAssertTrue(search.hold)
        XCTAssertTrue(control.lines.isEmpty)
        XCTAssertTrue(search.kept.isEmpty)
        control.profile.observedDX12 = true
        let result = search.finish(control, sample: sample(), played: true, compatible: true, verified: true)
        XCTAssertEqual(result?.result, .baseline)
        search = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(search))
        XCTAssertTrue(search.hold)
        let later = search.prepare(fresh, ask: false, repair: false)
        XCTAssertNil(later.trial)
        XCTAssertTrue(later.lines.isEmpty)
        search.finish(later, sample: sample(), played: true, compatible: true, verified: true)
        search.change(.hold)
        XCTAssertEqual(search.prepare(fresh, ask: false, repair: false).trial, .submission)
    }

    func testAutomaticPauseRemainsLocalToItsConfiguration() throws {
        var search = active()
        XCTAssertEqual(try run(&search, nil, played: false).result, .rejected)
        XCTAssertTrue(search.hold)
        let original = try JSONEncoder().encode(search)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        XCTAssertEqual(legacy.removeValue(forKey: "pausedByTrial") as? Bool, true)
        var prior = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONSerialization.data(withJSONObject: legacy))
        _ = prior.prepare(profile("different"), ask: false, repair: false)
        XCTAssertTrue(prior.hold)
        search = try JSONDecoder().decode(DeckTuneSearch.self, from: original)
        let control = search.prepare(profile("different"), ask: false, repair: false)
        XCTAssertFalse(search.hold)
        XCTAssertTrue(control.lines.isEmpty)
        XCTAssertEqual(search.finish(control, sample: sample(), played: true, compatible: true, verified: true)?.result, .baseline)
        XCTAssertEqual(try run(&search, sample(46, 34)).trial, .submission)
    }

    func testMissingReceiptCannotResumePausedExploration() throws {
        var search = active()
        try run(&search, sample(46, 34))
        try run(&search, sample(46, 34))
        search.change(.hold)
        XCTAssertEqual(try run(&search, sample(), verified: false).result, .skipped)
        XCTAssertTrue(search.kept.isEmpty)
        XCTAssertTrue(search.hold)
        XCTAssertEqual(try run(&search, sample()).result, .baseline)
        XCTAssertNil(try run(&search, sample()).trial)
        search.change(.restart)
        XCTAssertFalse(search.hold)
        XCTAssertEqual(try run(&search, sample()).result, .baseline)
        XCTAssertEqual(try run(&search, sample(46, 34)).trial, .submission)
    }

    func testIncompleteSessionNeverRetriesForever() throws {
        var search = active()
        XCTAssertEqual(try run(&search, nil).result, .skipped)
        XCTAssertFalse(search.hold)
        XCTAssertEqual(try run(&search, sample(seconds: 10)).result, .skipped)
        XCTAssertTrue(search.hold)
        XCTAssertNil(search.confirmation)
        XCTAssertEqual(try run(&search, sample()).applied, [])
        search.change(.hold)
        let lost = search.prepare(profile(), ask: false, repair: false)
        XCTAssertFalse(lost.applied.isEmpty)
        let safe = search.prepare(profile(), ask: false, repair: false)
        XCTAssertTrue(safe.applied.isEmpty)
        XCTAssertNotNil(safe.blocked)
        XCTAssertFalse(search.enabled)
        XCTAssertNil(search.inFlight)
        XCTAssertNil(search.finish(lost, sample: sample(), played: true, compatible: true, verified: true))
    }

    func testInclusiveTrialBoundariesAndAdjacentMeasurements() throws {
        func measured(_ frames: UInt64, _ p99: Double, stalls: Double = 0) -> DeckTuneSample {
            var value = sample()
            value.frames = frames
            value.p99 = p99
            value.stallSeconds = stalls
            value.stalls = stalls == 0 ? 0 : 1
            return value
        }
        func check(_ goal: DeckTuneGoal, _ base: DeckTuneSample, _ trial: DeckTuneSample,
                   passes: Bool, line: UInt = #line) throws {
            var search = DeckTuneSearch()
            search.change(.goal(goal))
            search.change(.toggle)
            XCTAssertEqual(try run(&search, base).result, .baseline, line: line)
            let first = try run(&search, trial)
            XCTAssertEqual(first.result, passes ? .pending : .rejected, first.reason, line: line)
            if passes && first.result == .pending {
                XCTAssertEqual(try run(&search, trial).result, .accepted, line: line)
            }
        }
        for count in UInt64(1952)...1954 {
            try check(.speed, measured(1860, 50.05), measured(count, 50.05), passes: count >= 1953)
        }
        for count in UInt64(2063)...2065 {
            try check(.smooth, measured(2150, 50.05), measured(count, 44.05), passes: count >= 2064)
        }
        for seconds in [5.399, 5.4, 5.401] {
            try check(.balanced, measured(1800, 50.05, stalls: 3), measured(2100, 44.05, stalls: seconds),
                      passes: seconds <= 5.4)
        }
        for p99 in [49.999, 50.0, 50.001] {
            try check(.speed, measured(2000, 47.5), measured(2200, p99), passes: p99 <= 50)
            try check(.smooth, measured(2000, 54), measured(2000, p99), passes: p99 <= 50)
            try check(.balanced, measured(2000, 48.5), measured(2300, p99), passes: p99 <= 50)
            try check(.balanced, measured(2000, 52.5), measured(2100, p99), passes: p99 <= 50)
        }
    }

    func testManualApprovalDoesNotEraseInconclusiveAttempts() throws {
        var search = active()
        for _ in 0..<2 {
            search.change(.select(.submission))
            XCTAssertEqual(try run(&search, nil, ask: true).result, .skipped)
        }
        XCTAssertTrue(search.hold)
        XCTAssertNil(search.approved)
        XCTAssertTrue(try run(&search, sample(), ask: true).applied.isEmpty)
    }

    func testChangesResetProofAndNeverOverrideProtectedSettings() throws {
        var search = active()
        try run(&search, sample(46, 36))
        try run(&search, sample(46, 36))
        for fresh in [profile("other"), profile(keys: ["async-submit"]), profile(cores: 4), profile(api: "D3D11")] {
            var copy = search
            let ticket = copy.prepare(fresh, ask: false, repair: false)
            XCTAssertTrue(ticket.applied.isEmpty)
            XCTAssertNil(copy.reference)
            XCTAssertEqual(copy.history, search.history)
            XCTAssertTrue(copy.tried.isEmpty)
        }
        search.change(.source(.scene))
        XCTAssertTrue(search.wins.isEmpty)
        XCTAssertNil(search.reference)
        XCTAssertEqual(try run(&search, sample()).result, .skipped)
        var scene = sample()
        scene.source = .scene
        XCTAssertEqual(try run(&search, scene).result, .baseline)
        XCTAssertEqual(try run(&search, sample(45, 34)).result, .skipped)
    }

    func testBoundedHistoryAndRoundTrip() throws {
        var search = active()
        for _ in 0..<25 { try run(&search, sample()) }
        XCTAssertEqual(search.history.count, DeckTuneSearch.historyLimit)
        XCTAssertNil(search.next)
        XCTAssertEqual(Set(search.tried).count, search.tried.count)
        let data = try JSONEncoder().encode(search)
        XCTAssertLessThan(data.count, 32 * 1024)
        let decoded = try JSONDecoder().decode(DeckTuneSearch.self, from: data)
        XCTAssertEqual(decoded, search)
        XCTAssertTrue(decoded.report(ask: false).contains(deckText("低帧", "1% low")))
        search.change(.restart)
        XCTAssertEqual(search.history.count, DeckTuneSearch.historyLimit)
        XCTAssertNil(search.reference)
        XCTAssertTrue(search.tried.isEmpty)
    }

    func testGoalDoesNotWasteTrialsAtTheCap() throws {
        var search = active()
        search.baseline = sample(59, 40)
        search.change(.goal(.speed))
        XCTAssertTrue(search.capped)
        XCTAssertNil(search.next)
        XCTAssertTrue(try run(&search, sample(59, 40)).applied.isEmpty)
        search.change(.goal(.smooth))
        XCTAssertFalse(search.capped)
        XCTAssertEqual(search.next, .quiet)
    }

    func testWorkloadHintsAndExplicitEmulatorFlags() {
        var context = profile(api: "D3D11")
        context.appleFeatures = true
        context.frequentUnmaps = true
        XCTAssertTrue(context.supported.contains(.instructions))
        XCTAssertTrue(context.supported.contains(.sections))
        var search = active(context)
        search.baseline?.busiestCore = 99
        XCTAssertEqual(search.next, .instructions)
        search.baseline?.gpu = 98
        XCTAssertFalse(search.candidates.contains(.tessellation))
        var small = profile(api: "D3D9", bits: 32)
        small.appleFeatures = true
        XCTAssertFalse(small.supported.contains(.instructions))
        let manual = profile(keys: ["env.FEX_HOSTFEATURES", "env.MADEIRA_SRV_DIRECT", "env.FEX_SMCCHECKS"])
        XCTAssertTrue(manual.protected.isSuperset(of: [.sections, .server, .instructions]))
    }

    func testManualComparisonIsDescriptiveAndCannotApproveAnything() throws {
        var search = active()
        let before = try XCTUnwrap(search.latest)
        let latest = try run(&search, sample(46, 33))
        let original = search
        let words = try XCTUnwrap(latest.comparing(to: before))
        XCTAssertTrue(words.contains("+15.0%"))
        XCTAssertTrue(words.contains("P99"))
        XCTAssertNil(latest.comparing(to: latest))
        XCTAssertEqual(search, original)
        XCTAssertTrue(search.kept.isEmpty)
        var different = sample(50, 33)
        different.cap = nil
        let changed = try run(&search, different)
        XCTAssertTrue(try XCTUnwrap(changed.comparing(to: before)).contains(deckText("仅供参考", "For reference only")))
        XCTAssertNil(changed.delta)
        XCTAssertNil(search.confirmation)
    }

    func testPerformanceFailureNeverClaimsAFrameGain() throws {
        var search = active()
        let event = try run(&search, sample(60, 46), played: false)
        XCTAssertNil(event.delta)
        XCTAssertTrue(search.hold)
        XCTAssertTrue(search.kept.isEmpty)
    }

    func testUserFeedbackOverridesHigherNumbers() throws {
        var search = active()
        try run(&search, sample(50, 35))
        var repeatRun = search.prepare(profile(), ask: false, repair: false)
        repeatRun.rejectedByPlayer = true
        let feedback = search.finish(repeatRun, sample: sample(59, 48), played: true, compatible: true, verified: true)
        XCTAssertEqual(feedback?.result, .rejected)
        XCTAssertNil(feedback?.delta)
        XCTAssertTrue(search.hold)
        XCTAssertEqual(search.kept, [])
        XCTAssertNil(search.confirmation)
    }
}
