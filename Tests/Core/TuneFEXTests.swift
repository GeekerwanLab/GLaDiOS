// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class TuneFEXTests: XCTestCase {
    private let series = DeckTuneFEX.reviewedSeries
    private var translator: DeckTuneFEX.Context {
        DeckTuneFEX.Context(build: "standard", series: series, bits: 64, keys: [])!
    }
    private let profile = DeckTuneProfile(fingerprint: "a", resolution: "1280x720", bits: 64,
                                          processors: 8, api: "D3D11", keys: [], cpuOverride: false)

    private func sample(_ fps: UInt64) -> DeckTuneSample {
        DeckTuneSample(source: .session, seconds: 60, frames: fps * 60, p99: 1200 / Double(fps),
                       worst: 80, stalls: 0, stallSeconds: 0, generated: 0, cap: 60,
                       thermal: 0, lowPower: false)
    }

    private func withWin() -> DeckTuneSearch {
        var state = DeckTuneSearch()
        state.change(.toggle)
        for rate: UInt64 in [38, 44, 44] {
            let run = state.prepare(profile, ask: false, repair: false, translator: translator)
            XCTAssertNil(run.fex)
            state.finish(run, sample: sample(rate), played: true, compatible: true, verified: true)
        }
        XCTAssertEqual(state.kept, [.park])
        return state
    }

    @discardableResult private func play(_ state: inout DeckTuneSearch, _ stage: DeckTuneFEX.Stage,
                                          _ rate: UInt64, ask: Bool = false,
                                          verified: Bool = true, stable: Bool = true,
                                          rejected: Bool = false) -> DeckTuneEvent? {
        var run = state.prepare(profile, ask: ask, repair: false, translator: translator)
        XCTAssertEqual(run.fex?.stage, stage)
        XCTAssertEqual(run.options, [.park])
        XCTAssertEqual(run.lines.count, stage == .baseline ? 1 : 2)
        XCTAssertNil(run.trial)
        XCTAssertEqual(state.activeRun, run.id)
        run.rejectedByPlayer = rejected
        return state.finish(run, sample: rate == 0 ? nil : sample(rate), played: true,
                            compatible: stable, verified: verified)
    }

    func testRealStandardBuildAndExplicitKeysOnly() {
        for build in [nil, "template", "experimental", "other"] {
            XCTAssertNil(DeckTuneFEX.Context(build: build, series: series, bits: 64, keys: []))
        }
        for value in [nil, "", "unknown", series.uppercased(), series + "\n", String(repeating: "b", count: 64)] {
            XCTAssertNil(DeckTuneFEX.Context(build: "standard", series: value, bits: 64, keys: []))
        }
        XCTAssertNil(DeckTuneFEX.Context(build: "standard", series: series, bits: 0, keys: []))
        let blocked = DeckTuneFEX.Context(build: "standard", series: series, bits: 32,
                                         keys: ["ENV.GLADIOS_FEX_scalar"])!
        XCTAssertEqual(blocked.available, [.simd, .bitfields])
        XCTAssertEqual(translator.available, DeckTuneFEX.allCases)
        var state = withWin()
        state.change(.startFEX(.scalar, blocked))
        XCTAssertNil(state.fex)
        let oldNext = state.next
        state.change(.select(.helpers))
        state.change(.startFEX(.simd, translator))
        XCTAssertNil(state.fex)
        XCTAssertEqual(state.approved, oldNext)
        state.change(.toggle)
        state.change(.startFEX(.scalar, translator))
        XCTAssertNil(state.fex)
    }

    func testManualChoiceNeedsCurrentTranslatorBeforePausing() throws {
        let context = try XCTUnwrap(DeckTuneFEX.Context(build: "standard", series: series, bits: 64,
                                                        keys: [], translatorIdentity: "current"))
        var state = withWin()
        for measured in [nil, "previous"] {
            state.profile?.translatorIdentity = measured
            let choices = state.trialChoices(fex: context)
            XCTAssertTrue(state.needsBaseline(for: context.translatorIdentity))
            XCTAssertNil(choices.manual)
            XCTAssertTrue(choices.ordinary.isEmpty)
            let before = state
            state.change(.startFEX(.scalar, context))
            XCTAssertEqual(state, before)
        }
        state.profile?.translatorIdentity = "current"
        state = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(state.trialChoices(fex: context).manual, context)
        state.change(.startFEX(.scalar, context))
        XCTAssertEqual(state.fex?.stage, .baseline)
        XCTAssertTrue(state.hold)
    }

    func testReplacedTranslatorBlocksOrdinaryTestsWithoutManualFEX() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DeckTuneStore(url: url, translatorIdentity: "current")
        var state = withWin()
        let option = try XCTUnwrap(state.candidates.last)
        for previous in [nil, "earlier"] {
            state.profile?.translatorIdentity = previous
            XCTAssertTrue(state.needsBaseline(for: "current"))
            XCTAssertEqual(state.trialChoices(for: "current", fex: nil).count, 0)
            XCTAssertEqual(state.headline(for: "current"), deckText("等待新基准", "Waiting for a new baseline"))
            for ask in [false, true] {
                let step = state.nextStep(ask: ask, translator: "current")
                XCTAssertNotEqual(step, state.nextStep(ask: ask))
                XCTAssertTrue(state.report(ask: ask, translator: "current").contains(step))
            }
            let raw = try JSONEncoder().encode(state)
            try raw.write(to: url, options: .atomic)
            for action in [DeckTuneSearch.Action.select(option), .select(try XCTUnwrap(state.next)), .skip] {
                XCTAssertThrowsError(try store.change(action, expecting: state.revision)) { error in
                    guard case DeckTuneStore.Failure.changed = error else { return XCTFail("Unexpected error") }
                }
                XCTAssertEqual(try Data(contentsOf: url), raw)
            }
            let paused = try store.change(.hold, expecting: state.revision)
            XCTAssertTrue(paused.hold)
            XCTAssertThrowsError(try store.change(.select(option), expecting: paused.revision))
            XCTAssertEqual(try store.load(), paused)
        }
        state.profile?.translatorIdentity = "current"
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        XCTAssertEqual(state.trialChoices(for: "current", fex: nil).ordinary, state.candidates)
        let selected = try store.change(.select(option), expecting: state.revision)
        XCTAssertEqual(selected.approved, option)
        XCTAssertEqual(selected.next, option)
    }

    func testStaleFEXApprovalIsRejectedButCancellationStillWorks() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var state = withWin()
        state.change(.startFEX(.simd, translator))
        play(&state, .baseline, 45)
        let request = try XCTUnwrap(state.fex?.descriptor)
        let store = DeckTuneStore(url: url, translatorIdentity: "current")
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        XCTAssertThrowsError(try store.change(.approveFEX(request), expecting: state.revision))
        XCTAssertEqual(try store.load(), state)
        let cancelled = try store.change(.cancelFEX, expecting: state.revision)
        XCTAssertNil(cancelled.fex)
        XCTAssertTrue(cancelled.hold)
        XCTAssertEqual(cancelled.wins, state.wins)
    }

    func testTrialListAndCountShareOneFilteredSnapshot() throws {
        var state = withWin()
        var reads = 0
        func context(_ bits: Int, keys: Set<String> = []) -> DeckTuneFEX.Context? {
            reads += 1
            return DeckTuneFEX.Context(build: "standard", series: series, bits: bits, keys: keys)
        }

        let ordinary = state.candidates
        let both = state.trialChoices(fex: context(64, keys: [DeckTuneFEX.lea.key]))
        XCTAssertEqual(both.ordinary, ordinary)
        XCTAssertEqual(both.manual?.available, DeckTuneFEX.allCases.filter { $0 != .lea })
        XCTAssertEqual(both.count, ordinary.count + 5)
        XCTAssertTrue(both.detail.contains(deckText("5 项 FEX", "Manual FEX tests: 5")))
        XCTAssertEqual(reads, 1)
        state.change(.select(try XCTUnwrap(ordinary.first)))
        XCTAssertNil(state.trialChoices(fex: context(64)).manual)
        XCTAssertEqual(reads, 1)

        state = withWin()
        for _ in ordinary { state.change(.skip) }
        let manual = state.trialChoices(fex: context(64))
        XCTAssertEqual(manual.count, 6)
        XCTAssertTrue(manual.detail.contains(deckText("6 项 FEX", "manual selection: 6")))
        XCTAssertEqual(state.trialChoices(fex: context(32)).count, 0)
        XCTAssertEqual(state.trialChoices(fex: nil).count, 0)
        XCTAssertEqual(state.trialChoices(fex: context(64, keys: Set(DeckTuneFEX.allCases.map(\.key)))).count, 0)
        XCTAssertNil(state.next)

        var wow = DeckTuneSearch()
        wow.enabled = true
        wow.profile = DeckTuneProfile(fingerprint: "32", resolution: "800x600", bits: 32,
                                      processors: 4, api: nil, keys: [], cpuOverride: false)
        wow.baseline = sample(44)
        let filtered = wow.trialChoices(fex: context(32, keys: [DeckTuneFEX.scalar.key]))
        XCTAssertEqual(filtered.manual?.available, [.simd, .bitfields])
        XCTAssertEqual(filtered.count, wow.candidates.count + 2)
    }

    func testInheritedSwitchChangeInvalidatesOnlyTheManualPlan() throws {
        let before = withWin()
        let original = try XCTUnwrap(DeckTuneFEX.Context(build: "standard", series: series, bits: 64,
                                                         keys: [], snapshot: .init(settings: [DeckTuneFEX.scalar.key: .on])))
        for value in [nil, DeckTuneFEX.Setting.off, .empty, .invalid] {
            var state = before
            state.change(.startFEX(.simd, original))
            let control = state.prepare(profile, ask: false, repair: false, translator: original)
            state.finish(control, sample: sample(44), played: true, compatible: true, verified: true)
            state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
            state = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(state))
            XCTAssertEqual(state.fex?.snapshot?.settings[DeckTuneFEX.scalar.key], .on)
            let changed = DeckTuneFEX.Context(build: "standard", series: series, bits: 64,
                                              keys: [], snapshot: .init(settings: value.map { [DeckTuneFEX.scalar.key: $0] } ?? [:]))
            let launch = state.prepare(profile, ask: false, repair: false, translator: changed)
            XCTAssertNil(launch.fex)
            XCTAssertNotNil(launch.blocked)
            XCTAssertNil(state.fex)
            XCTAssertTrue(state.hold)
            XCTAssertEqual(state.wins, before.wins)
            XCTAssertEqual(state.profile, before.profile)
        }
    }

    func testOlderApprovalWithoutManualSnapshotCannotBeApplied() throws {
        let before = withWin()
        var state = before
        state.change(.startFEX(.scalar, translator))
        play(&state, .baseline, 45)
        state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
        state.fex?.snapshot = nil
        state.fex?.activeSiblings = nil
        state = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(state))
        let launch = state.prepare(profile, ask: false, repair: false, translator: translator)
        XCTAssertTrue(launch.lines.isEmpty)
        XCTAssertNil(launch.fex)
        XCTAssertNil(state.fex)
        XCTAssertTrue(state.hold)
        XCTAssertEqual(state.wins, before.wins)
    }

    func testFreshControlAndTwoOneShotApprovalsPreserveOrdinaryStack() {
        for ask in [true, false] {
            let saved = withWin()
            var state = saved
            state.change(.startFEX(.scalar, translator))
            XCTAssertNil(state.next)
            XCTAssertTrue(state.hold)
            XCTAssertEqual(play(&state, .baseline, 45, ask: ask)?.result, .baseline)
            for (stage, rate) in [(DeckTuneFEX.Stage.trial, UInt64(49)), (.confirmation, 48)] {
                let unconfirmed = state.prepare(profile, ask: ask, repair: false, translator: translator)
                XCTAssertNil(unconfirmed.fex)
                XCTAssertEqual(unconfirmed.lines, [DeckTuneOption.park.line])
                state.finish(unconfirmed, sample: sample(60), played: true, compatible: true, verified: true)
                state.change(.approveFEX(state.fex!.descriptor))
                let event = play(&state, stage, rate, ask: ask)
                XCTAssertEqual(event?.reference, sample(45))
                XCTAssertEqual(event?.result, stage == .trial ? .pending : .accepted)
                XCTAssertEqual(state.fex?.approved, false)
            }
            XCTAssertEqual(state.fex?.winner, sample(48))
            XCTAssertEqual(play(&state, .retained, 47)?.result, .retained)
            state.change(.cancelFEX)
            XCTAssertNil(state.fex)
            XCTAssertTrue(state.hold)
            XCTAssertEqual(state.wins, saved.wins)
            XCTAssertEqual(state.tried, saved.tried)
            XCTAssertEqual(state.baseline, saved.baseline)
            XCTAssertEqual(state.profile, saved.profile)
            XCTAssertTrue(state.history.starts(with: saved.history))
        }
    }

    func testNoFalseWinsFromFailedMissingOrStaleProof() {
        let saved = withWin()
        for failure in ["slow", "unstable", "missing", "marked", "twice", "changed", "old"] {
            var state = saved
            state.change(.startFEX(.simd, translator))
            play(&state, .baseline, 45)
            state.change(.approveFEX(state.fex!.descriptor))
            switch failure {
            case "slow": XCTAssertEqual(play(&state, .trial, 46)?.result, .rejected)
            case "unstable": XCTAssertEqual(play(&state, .trial, 55, stable: false)?.result, .rejected)
            case "missing": XCTAssertNil(play(&state, .trial, 55, verified: false)?.delta)
            case "marked": XCTAssertNil(play(&state, .trial, 55, rejected: true)?.delta)
            case "twice":
                play(&state, .trial, 0)
                XCTAssertEqual(state.fex?.approved, false)
                state.change(.approveFEX(state.fex!.descriptor))
                play(&state, .trial, 0)
            case "changed":
                let new = DeckTuneFEX.Context(build: "standard", series: String(repeating: "b", count: 64),
                                               bits: 64, keys: [])
                let run = state.prepare(profile, ask: false, repair: false, translator: new)
                XCTAssertNil(run.fex)
                XCTAssertNotNil(run.blocked)
            default:
                let stale = state.prepare(profile, ask: false, repair: false, translator: translator)
                let fresh = state.prepare(profile, ask: false, repair: false, translator: translator)
                XCTAssertTrue(fresh.lines.isEmpty)
                XCTAssertFalse(state.enabled)
                XCTAssertNil(state.finish(stale, sample: sample(55), played: true, compatible: true, verified: true))
            }
            XCTAssertNil(state.fex, failure)
            XCTAssertTrue(state.hold)
            XCTAssertEqual(state.wins, saved.wins)
            XCTAssertEqual(state.history, saved.history)
            XCTAssertEqual(state.tried, saved.tried)
        }
    }

    func testOrdinaryLaunchDoesNotDependOnAvailability() {
        var normal = withWin()
        var standard = normal
        let id = UUID()
        let a = normal.prepare(profile, ask: false, repair: false, id: id)
        let b = standard.prepare(profile, ask: false, repair: false, id: id, translator: translator)
        XCTAssertEqual(a, b)
        XCTAssertEqual(normal, standard)
        XCTAssertEqual(a.trial, .helpers)
        XCTAssertNil(a.fex)
    }

    func testApprovalHasOneOptionAndStageAndIsNotUsedByBlockedLaunch() throws {
        var state = withWin()
        state.change(.startFEX(.simd, translator))
        play(&state, .baseline, 45)
        let initial = try XCTUnwrap(state.fex?.descriptor)
        state.change(.approveFEX(.init(option: .scalar, stage: .trial, series: series)))
        XCTAssertEqual(state.fex?.approved, false)
        state.change(.approveFEX(initial))
        let repair = state.prepare(profile, ask: false, repair: true, translator: translator)
        XCTAssertTrue(repair.lines.isEmpty)
        state.finish(repair, sample: sample(50), played: true, compatible: true, verified: true)
        XCTAssertEqual(state.fex?.approved, true)
        play(&state, .trial, 50)
        state.change(.approveFEX(initial))
        XCTAssertEqual(state.fex?.approved, false)
        let repeatRequest = try XCTUnwrap(state.fex?.descriptor)
        state.change(.approveFEX(repeatRequest))
        XCTAssertEqual(play(&state, .confirmation, 45)?.result, .rejected)
        XCTAssertNil(state.fex)
        XCTAssertEqual(state.kept, [.park])
        XCTAssertTrue(state.hold)
    }

    func testInterruptedManualMarkerCannotSettleAsOrdinaryOnDowngrade() throws {
        var state = withWin()
        state.change(.startFEX(.simd, translator))
        play(&state, .baseline, 45)
        state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
        let request = state.prepare(profile, ask: false, repair: false, translator: translator)
        XCTAssertEqual(state.activeRun, request.id)
        XCTAssertNil(state.inFlight)
        XCTAssertNotEqual(state.revision, request.id)
        var oldTicket = request
        oldTicket.fex = nil
        XCTAssertNil(state.finish(oldTicket, sample: sample(60), played: true, compatible: true, verified: true))
        XCTAssertEqual(state.activeRun, request.id)
        XCTAssertEqual(state.finish(request, sample: sample(50), played: true, compatible: true,
                                    verified: true)?.result, .pending)
    }

    func testLostLogDoesNotDiscardEarlierWinsOrAuthorizeAnotherTrial() throws {
        var state = withWin()
        state.change(.startFEX(.simd, translator))
        play(&state, .baseline, 45)
        state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
        let store = DeckTuneStore(url: url)
        let plan = try store.prepare(profile, ask: false, repair: false, blocked: nil, translator: translator)
        XCTAssertEqual(try store.load().fex?.approved, true)
        let run = try plan.begin()
        XCTAssertThrowsError(try plan.begin())
        XCTAssertEqual(try store.load().fex?.approved, false)
        try store.cancel(UUID(), lostLog: true)
        XCTAssertEqual(try store.load().activeRun, run.id)
        try store.cancel(run.id, lostLog: true)
        let recovered = try store.load()
        XCTAssertNil(recovered.fex)
        XCTAssertNil(recovered.activeRun)
        XCTAssertFalse(recovered.enabled)
        XCTAssertEqual(recovered.wins, state.wins)
        XCTAssertEqual(recovered.history, state.history)
        XCTAssertNil(try store.finish(run, sample: sample(51), played: true, compatible: true, verified: true))
    }

    func testProfileResetDuringManualSearchNeverRestartsOrdinaryTrials() throws {
        for stage in [DeckTuneFEX.Stage.baseline, .trial, .confirmation, .retained] {
            var state = withWin()
            state.change(.startFEX(.scalar, translator))
            if stage != .baseline { play(&state, .baseline, 45) }
            if stage == .confirmation || stage == .retained {
                state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
                play(&state, .trial, 50)
            }
            if stage == .retained {
                state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor)))
                play(&state, .confirmation, 50)
            }
            if stage.isTest { state.change(.approveFEX(try XCTUnwrap(state.fex?.descriptor))) }
            let changed = DeckTuneProfile(fingerprint: "edited", resolution: "960x540", bits: 64,
                                          processors: 8, api: "D3D12", keys: [], cpuOverride: false)
            var control = state.prepare(changed, ask: false, repair: false, translator: translator)
            XCTAssertTrue(control.lines.isEmpty)
            XCTAssertNil(state.fex)
            XCTAssertTrue(state.hold)
            control.profile.observedDX12 = true
            let result = state.finish(control, sample: sample(40), played: true, compatible: true, verified: true)
            XCTAssertEqual(result?.result, .baseline)
            XCTAssertTrue(state.hold)
            state = try JSONDecoder().decode(DeckTuneSearch.self, from: JSONEncoder().encode(state))
            let later = state.prepare(changed, ask: false, repair: false, translator: translator)
            XCTAssertNil(later.trial)
            XCTAssertTrue(later.lines.isEmpty)
            state.finish(later, sample: sample(40), played: true, compatible: true, verified: true)
            state.change(.hold)
            XCTAssertEqual(state.prepare(changed, ask: false, repair: false, translator: translator).trial, .submission)
        }
    }

    func testLegacyFieldsNeverContainNewOptionCases() throws {
        var state = withWin()
        let saved = state
        let initial = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        XCTAssertNil(initial["fex"])
        XCTAssertNil(initial["fexHistory"])
        XCTAssertNil(initial["pausedByFEX"])
        state.change(.startFEX(.simd, translator))
        play(&state, .baseline, 45)
        state.change(.approveFEX(state.fex!.descriptor))
        play(&state, .trial, 52)
        state.change(.approveFEX(state.fex!.descriptor))
        play(&state, .confirmation, 52)
        let payload = try JSONEncoder().encode(state)
        XCTAssertEqual(try JSONDecoder().decode(DeckTuneSearch.self, from: payload), state)
        var legacy = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
        legacy["fex"] = nil
        legacy["fexHistory"] = nil
        legacy["pausedByFEX"] = nil
        let stripped = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertFalse(String(decoding: stripped, as: UTF8.self).contains("GLADIOS_FEX"))
        let old = try JSONDecoder().decode(DeckTuneSearch.self, from: stripped)
        XCTAssertEqual(old.wins, saved.wins)
        XCTAssertEqual(old.history, saved.history)
        XCTAssertEqual(old.tried, saved.tried)
        XCTAssertNil(old.fex)
        XCTAssertTrue(old.hold)
        XCTAssertTrue(state.report(ask: false).contains(DeckTuneFEX.simd.line))
        XCTAssertFalse(state.report(ask: false).contains(series))
    }
}
