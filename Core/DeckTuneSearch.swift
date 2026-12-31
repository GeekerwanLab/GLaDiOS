// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// A ticket describes exactly one launch, including the already proven
/// adjustments. Only the new option is being evaluated, against that stack.
struct DeckTuneRun: Codable, Equatable {
    let id: UUID
    var profile: DeckTuneProfile
    let kept: [DeckTuneOption]
    let trial: DeckTuneOption?
    let source: DeckTuneSample.Source
    let testing: Bool
    let repair: Bool
    let blocked: String?
    var rejectedByPlayer: Bool?
    var fex: DeckTuneFEX.Request?
    var expectedFEX: Set<DeckTuneFEX>?
    var activeFEX: Set<DeckTuneFEX>?
    // Only a digest of the research inputs, never raw environment values.
    var researchFiles: String?
    var researchExportMatched: Bool?
    var options: [DeckTuneOption] { kept + [trial].compactMap { $0 } }
    var applied: [String] { options.map(\.line) + (fex?.lines ?? []) }
    var lines: [String] { applied }
}

struct DeckTuneEvent: Codable, Equatable, Identifiable {
    enum Result: String, Codable {
        case recorded, baseline, pending, accepted, rejected, skipped, stopped, retained
        var title: String {
            switch self {
            case .recorded: deckText("已记录", "Recorded")
            case .baseline: deckText("基准", "Baseline")
            case .pending: deckText("待复测", "Retest needed")
            case .accepted: deckText("已保留", "Kept")
            case .rejected: deckText("已撤回", "Reverted")
            case .skipped: deckText("未计分", "Not scored")
            case .stopped: deckText("已停用", "Disabled")
            case .retained: deckText("已验证方案", "Verified settings")
            }
        }
    }

    let id: UUID
    let date: Date
    let resolution: String
    let api: DeckTuneProfile.API
    let applied: [DeckTuneOption]
    let trial: DeckTuneOption?
    let goal: DeckTuneGoal
    let result: Result
    let reason: String
    var displayReason: String { DeckTuneReason.display(reason) }
    let sample: DeckTuneSample?
    let reference: DeckTuneSample?

    var fex: DeckTuneFEX.Request?
    var lines: [String] { applied.map(\.line) + (fex?.lines ?? []) }
    var title: String { fex?.title ?? trial?.title ?? (applied.isEmpty ? deckText("原配置", "Original settings") : deckText("已验证组合", "Verified settings")) }
    var delta: String? {
        guard let reference else { return nil }
        return sample?.difference(from: reference)
    }
}

struct DeckTuneSearch: Codable, Equatable {
    struct Win: Codable, Equatable {
        let option: DeckTuneOption
        let sample: DeckTuneSample
    }
    static let historyLimit = 12
    var enabled = false
    var hold = false
    var goal = DeckTuneGoal.balanced
    var source = DeckTuneSample.Source.session
    var allowTessellation = false
    var profile: DeckTuneProfile?
    var baseline: DeckTuneSample?
    var wins: [Win] = []
    var tried: [DeckTuneOption] = []
    var choice: DeckTuneOption?
    var approved: DeckTuneOption?
    var confirmation: Win?
    var misses = 0
    var history: [DeckTuneEvent] = []
    var revision: UUID?
    var inFlight: UUID?
    var fex: DeckTuneFEX.Experiment?
    // Keep this optional so games that never ran manual trials encode as before.
    // Only explicitly resuming or selecting an ordinary trial releases the queue.
    private var pausedByFEX: Bool?
    // Failures and misses pause only the current search. Older records
    // don't identify the cause, so keep their pause on a profile change.
    private var pausedByTrial: Bool?
    var fexHistory: [DeckTuneEvent]?

    var activeRun: UUID? { inFlight ?? fex?.running }
    var records: [DeckTuneEvent] {
        guard let fexHistory else { return history }
        return Array((history + fexHistory).sorted { $0.date < $1.date }.suffix(Self.historyLimit))
    }

    var kept: [DeckTuneOption] { wins.map(\.option) }
    var reference: DeckTuneSample? { wins.last?.sample ?? baseline }
    var latest: DeckTuneEvent? { records.last }
    // The selected module is known even in builds without manual FEX tests.
    // Temporary launch overrides are intentionally outside this comparison.
    func needsBaseline(for translator: String?) -> Bool {
        guard let translator, reference != nil else { return false }
        return profile?.translatorIdentity != translator
    }

    var capped: Bool { goal == .speed && reference?.nearCap == true }
    var candidates: [DeckTuneOption] {
        guard let profile, let base = reference, !capped else { return [] }
        var first: [DeckTuneOption] = []
        if goal == .smooth || base.nearCap || (base.low ?? 0) < base.fps * 0.60 {
            first += [.park, .quiet, .helpers]
        }
        if (base.gpu ?? 0) >= 90 { first.append(.tessellation) }
        if (base.busiestCore ?? 0) >= 85 { first += [.submission, .instructions, .server, .hints, .workers6, .workers4] }
        let supported = profile.supported
        var seen = Set<DeckTuneOption>()
        return (first + supported).filter { option in
            supported.contains(option) && !profile.protected.contains(option) &&
                !tried.contains(option) && !kept.contains(where: { $0.key == option.key }) &&
                (option != .tessellation || allowTessellation) && seen.insert(option).inserted
        }
    }
    var next: DeckTuneOption? {
        guard fex == nil else { return nil }
        let available = candidates
        for option in [confirmation?.option, choice].compactMap({ $0 }) where available.contains(option) {
            return option
        }
        return available.first
    }

    mutating func clearPlan() {
        choice = nil
        approved = nil
        confirmation = nil
        misses = 0
    }

    /// Keep reports, but never carry wins or approvals into a new baseline.
    mutating func resetSearch() {
        clearPlan()
        if fex != nil { pausedByFEX = true }
        fex = nil
        profile = nil
        baseline = nil
        wins = []
        tried = []
        hold = pausedByFEX == true || (hold && pausedByTrial != true)
        pausedByTrial = nil
    }

    /// An unscored overlay must never be silently applied on another launch.
    mutating func abandonTrial() {
        if fex?.running != nil && inFlight == nil {
            fex = nil
            hold = true
            enabled = false
            return
        }
        resetSearch()
        enabled = false
        inFlight = nil
    }

    enum Action: Equatable {
        case toggle, hold, restart, undo, geometry, skip
        case startFEX(DeckTuneFEX, DeckTuneFEX.Context), approveFEX(DeckTuneFEX.Request), cancelFEX
        case goal(DeckTuneGoal), source(DeckTuneSample.Source), select(DeckTuneOption)
    }

    mutating func change(_ action: Action) {
        if fex != nil {
            switch action {
            case .approveFEX, .cancelFEX, .toggle: break
            default: return
            }
        }
        switch action {
        case .startFEX(let option, let context):
            guard canSelectFEX, context.bits == profile?.bits, !needsBaseline(for: context.translatorIdentity),
                  context.available.contains(option) else { return }
            hold = true
            pausedByTrial = nil
            pausedByFEX = true
            fex = DeckTuneFEX.Experiment(option: option, series: context.series, snapshot: context.snapshot)
        case .approveFEX(let request):
            guard enabled, activeRun == nil, request.stage.isTest, fex?.descriptor == request else { return }
            fex?.approved = true
        case .cancelFEX:
            guard fex != nil else { return }
            fex = nil
            hold = true
        case .toggle:
            if fex?.winner == nil { fex = nil }
            enabled.toggle()
            clearPlan()
        case .hold:
            hold.toggle()
            pausedByTrial = nil
            pausedByFEX = nil
            approved = nil
            misses = 0
        case .goal(let value):
            guard goal != value else { return }
            goal = value
            if !wins.isEmpty { resetSearch() }
            else { clearPlan(); tried = [] }
        case .source(let value):
            guard value != source else { return }
            source = value
            resetSearch()
        case .geometry:
            allowTessellation.toggle()
            if !allowTessellation {
                // A later win was tested *with* this option, so it must go too.
                if let index = kept.firstIndex(of: .tessellation) {
                    wins.removeSubrange(index...)
                    clearPlan()
                }
                if choice == .tessellation || confirmation?.option == .tessellation { clearPlan() }
                tried.removeAll { $0 == .tessellation }
            }
            approved = nil
        case .restart:
            hold = false
            resetSearch()
        case .undo:
            guard !wins.isEmpty else { return }
            wins.removeLast()
            clearPlan()
            hold = true
            pausedByTrial = nil
        case .skip:
            guard let option = next else { return }
            tried.append(option)
            clearPlan()
        case .select(let option):
            guard candidates.contains(option) else { return }
            // Approving the retry of the same inconclusive trial must not
            // erase its miss count and defeat the two-miss pause.
            if option != next { clearPlan() }
            choice = option
            approved = option
            hold = false
            pausedByTrial = nil
            pausedByFEX = nil
        }
    }

    /// Called afresh before every export. A profile on disk is evidence about
    /// the past only. Revalidate every key and capability at the point of use.
    mutating func prepare(_ fresh: DeckTuneProfile, ask: Bool, repair: Bool,
                          blocked: String? = nil, id: UUID = UUID(),
                          translator: DeckTuneFEX.Context? = nil) -> DeckTuneRun {
        var current = fresh
        var reason = blocked
        if activeRun != nil {
            abandonTrial()
            reason = DeckTuneReason.unfinished.archived
        }
        let sameBackground: Bool
        if let old = profile, let previous = fex?.snapshot, let translator {
            sameBackground = previous.sameBackground(as: translator.snapshot, old: old, fresh: fresh)
        } else {
            sameBackground = false
        }
        if let old = profile, old.fingerprint == fresh.fingerprint || sameBackground {
            current.observedDX12 = old.observedDX12
            current.dxmt9 = old.dxmt9
            current.appleFeatures = old.appleFeatures
            current.frequentUnmaps = old.frequentUnmaps
        }
        if (current != profile && !sameBackground) || (baseline == nil && !wins.isEmpty) || kept.contains(where: {
            current.protected.contains($0) || !current.supported.contains($0) ||
                ($0 == .tessellation && !allowTessellation)
        }) || Set(kept.map(\.key)).count != kept.count ||
            (reference != nil && (reference?.source != source || reference?.exclusion != nil)) {
            resetSearch()
        }
        profile = current
        if let plan = fex, !plan.valid(in: translator, search: self) {
            fex = nil
            hold = true
            reason = DeckTuneReason.differentBuild.archived
        } else if let translator {
            fex?.snapshot = translator.snapshot
        }
        let mayApply = enabled && !repair && reason == nil
        let test = mayApply && fex == nil && !hold && (!ask || approved == next) ? next : nil
        if test != nil { approved = nil }
        var run = DeckTuneRun(id: id, profile: current, kept: mayApply ? kept : [], trial: test,
                              source: source, testing: enabled, repair: repair, blocked: reason)
        // Durable at session start. A lost marker or unreadable log cannot
        // silently run a risky candidate over and over on subsequent starts.
        if mayApply, let request = fex?.request {
            run.fex = request
            run.expectedFEX = fex?.expectedSiblings
            fex?.approved = false
            // A downgraded build ignores the FEX ticket. A different
            // revision also stops its analyzer from scoring this marker
            // as an ordinary run with just the previously kept options.
            fex?.running = id
            revision = UUID()
        } else {
            inFlight = run.applied.isEmpty ? nil : id
            revision = id
        }
        return run
    }

    /// Decide only after the ordinary compatibility verdict is known. A failed
    /// experiment is never evidence against the user's working configuration.
    @discardableResult
    mutating func finish(_ run: DeckTuneRun, sample: DeckTuneSample?, played: Bool,
                         compatible: Bool, verified: Bool, now: Date = Date()) -> DeckTuneEvent? {
        guard (fex?.running ?? revision) == run.id,
              (run.fex != nil) == (fex?.running != nil) else { return nil }
        revision = UUID()
        inFlight = nil
        let old = run.fex == nil ? reference : fex?.baseline
        let verdict: (DeckTuneEvent.Result, String)
        if let request = run.fex {
            fex?.running = nil
            verdict = judgeFEX(request, sample: sample, siblings: run.activeFEX ?? [],
                               verified: verified && profile == run.profile,
                               stable: played && compatible && run.rejectedByPlayer != true)
        } else {
            verdict = judge(run, sample: sample, played: played, compatible: compatible, verified: verified)
        }
        let event = DeckTuneEvent(id: run.id, date: now, resolution: run.profile.resolution, api: run.profile.api,
                                 applied: run.options, trial: run.trial, goal: goal, result: verdict.0,
                                 reason: verdict.1, sample: sample,
                                 reference: (run.trial != nil || run.fex?.stage.isTest == true) && played &&
                                     compatible && run.rejectedByPlayer != true && verdict.0 != .skipped ? old : nil,
                                 fex: run.fex)
        if run.fex != nil {
            fexHistory = Array(((fexHistory ?? []) + [event]).suffix(Self.historyLimit))
        } else {
            history = Array((history + [event]).suffix(Self.historyLimit))
        }
        return event
    }

    private mutating func judge(_ run: DeckTuneRun, sample: DeckTuneSample?, played: Bool,
                                compatible: Bool, verified: Bool) -> (DeckTuneEvent.Result, String) {
        if !run.applied.isEmpty && (!played || !compatible || run.rejectedByPlayer == true) {
            let reason = run.rejectedByPlayer == true ? DeckTuneReason.reported.archived : DeckTuneReason.problem.archived
            if let trial = run.trial {
                tried.append(trial)
                clearPlan()
                hold = true
                pausedByTrial = true
                return (.rejected, reason + DeckTuneReason.revertTrial.archived)
            }
            resetSearch()
            enabled = false
            return (.stopped, reason + DeckTuneReason.disableChanges.archived)
        }
        if let reason = run.blocked { return (.skipped, reason) }
        if run.repair || !compatible || !played {
            return (.skipped, DeckTuneReason.compatibility.archived)
        }
        if profile != run.profile {
            resetSearch()
            profile = run.profile
            if !run.applied.isEmpty { return (.skipped, DeckTuneReason.graphicsChanged.archived) }
        }
        if !verified {
            if let trial = run.trial {
                tried.append(trial)
                clearPlan()
                return (.skipped, DeckTuneReason.notApplied.archived)
            }
            resetSearch()
            return (.skipped, DeckTuneReason.unverified.archived)
        }
        guard let sample, sample.source == source else {
            return miss(run, source == .scene ? DeckTuneReason.recordScene.archived : DeckTuneReason.noFrames.archived)
        }
        if let why = sample.exclusion { return miss(run, why) }
        guard let base = reference, let option = run.trial else {
            if run.applied.isEmpty && (baseline == nil || (!enabled && wins.isEmpty && confirmation == nil)) {
                baseline = sample
                misses = 0
                return (.baseline, DeckTuneReason.baseline.archived)
            }
            return run.applied.isEmpty ? (.recorded, DeckTuneReason.noChange.archived) : (.retained, DeckTuneReason.kept.archived)
        }
        switch goal.compare(sample, to: base) {
        case .incomparable(let why):
            return miss(run, why)
        case .reject(let why):
            tried.append(option)
            clearPlan()
            return (.rejected, why)
        case .improved:
            misses = 0
            guard let confirmation, confirmation.option == option,
                  goal.compare(confirmation.sample, to: base) == .improved else {
                confirmation = Win(option: option, sample: sample)
                return (.pending, DeckTuneReason.confirm.archived)
            }
            wins.append(Win(option: option, sample: sample))
            tried.append(option)
            clearPlan()
            return (.accepted, DeckTuneReason.accepted.archived)
        }
    }

    private mutating func miss(_ run: DeckTuneRun, _ reason: String) -> (DeckTuneEvent.Result, String) {
        guard run.trial != nil else { return (.skipped, reason) }
        choice = run.trial
        confirmation = nil
        if misses >= 1 {
            hold = true
            pausedByTrial = true
            clearPlan()
            return (.skipped, reason + DeckTuneReason.paused.archived)
        }
        misses = 1
        return (.skipped, reason)
    }
}
