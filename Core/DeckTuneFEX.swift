// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// These are never DeckTuneOption values. Older builds can ignore the optional
/// experiment fields without encountering unknown enum cases in their own data.
enum DeckTuneFEX: String, CaseIterable, Codable {
    case scalar = "SCALAR", simd = "SIMD", bitfields = "BITFIELDS"
    case lea = "LEA", branchMoves = "BRANCH_MOVES", setCC = "SETCC"

    var key: String { "env.GLADIOS_FEX_" + rawValue }
    var line: String { key + " = 1" }
    func supports(_ bits: Int) -> Bool {
        bits == 64 || (bits == 32 && (self == .scalar || self == .simd || self == .bitfields))
    }

    var title: String {
        switch self {
        case .scalar: deckText("FEX 标量运算", "FEX Scalar Arithmetic")
        case .simd: deckText("FEX 向量运算（SIMD）", "FEX Vector Arithmetic (SIMD)")
        case .bitfields: deckText("FEX 位域运算", "FEX Bitfield Operations")
        case .lea: deckText("FEX 地址计算（LEA）", "FEX Address Calculation (LEA)")
        case .branchMoves: deckText("FEX 条件复制", "FEX Conditional Moves")
        case .setCC: deckText("FEX 条件写入（SETcc）", "FEX Conditional Writes (SETcc)")
        }
    }
    var detail: String {
        switch self {
        case .scalar: deckText("精简浮点运算后的合并。仅在转译器关闭 AFP 时可用。",
                "Simplify merges after floating-point operations. Available only when AFP is off.")
        case .simd: deckText("简化部分向量重排和比较。", "Simplify some vector shuffles and comparisons.")
        case .bitfields: deckText("合并部分移位和掩码运算。", "Combine some shift and mask operations.")
        case .lea: deckText("精简只需要低 32 位的地址计算。", "Simplify address calculations that use only the low 32 bits.")
        case .branchMoves: deckText("用条件选择替代部分跳转。分支容易预测时可能更慢。",
                "Replace some branches with conditional selects. Predictable branches may run slower.")
        case .setCC: deckText("直接向已清零的寄存器写入条件结果。",
                "Write conditional results directly to registers that are already zero.")
        }
    }

    // Only this reviewed series has the option set and module diagnostics
    // understood by the manual trials. Unknown builds keep ordinary tuning.
    static let reviewedSeries = "ddba1fbc3fa494ca18cb7cebc5b65e287771d827f1d1805f15901944688b73f6"

    // Absent keys stay absent. Never write unrecognized raw values to disk.
    enum Setting: String, Codable {
        case empty, off, on, invalid

        init(_ text: String) {
            switch text {
            case "": self = .empty
            case "0": self = .off
            case "1": self = .on
            default: self = .invalid
            }
        }
    }

    struct Snapshot: Codable, Equatable {
        var settings: [String: Setting] = [:]
        var original: String?
        var background: String?

        // Preserve ordinary wins only when the old and new launch profiles
        // are bound to the same non-FEX inputs. A real profile edit still
        // follows the ordinary baseline reset path.
        func sameBackground(as next: Snapshot, old: DeckTuneProfile, fresh: DeckTuneProfile) -> Bool {
            original == old.fingerprint && next.original == fresh.fingerprint &&
                background != nil && background == next.background &&
                old.bits == fresh.bits && old.processors == fresh.processors &&
                old.resolution == fresh.resolution && old.detected == fresh.detected &&
                old.protected == fresh.protected
        }
    }

    struct Context: Equatable {
        let bits: Int
        let series: String
        let available: [DeckTuneFEX]
        let snapshot: Snapshot
        let translatorIdentity: String?

        // Defer the configuration reads until the bundled translator is known.
        init?(build: String?, series: String?, bits: Int, keys: Set<String>,
              translatorIdentity: String? = nil,
              snapshot: @autoclosure () -> Snapshot? = Snapshot()) {
            guard build == "standard", let series, series == DeckTuneFEX.reviewedSeries,
                  bits == 32 || bits == 64, let snapshot = snapshot() else { return nil }
            self.series = series
            self.bits = bits
            self.snapshot = snapshot
            self.translatorIdentity = translatorIdentity
            let taken = Set(keys.union(snapshot.settings.keys).map { $0.lowercased() })
            available = DeckTuneFEX.allCases.filter { $0.supports(bits) && !taken.contains($0.key.lowercased()) }
        }
    }

    enum Stage: String, Codable {
        case baseline, trial, confirmation, retained
        var isTest: Bool { self == .trial || self == .confirmation }
    }

    struct Request: Codable, Equatable {
        let option: DeckTuneFEX
        let stage: Stage
        let series: String
        var applies: Bool { stage != .baseline }
        var lines: [String] { applies ? [option.line] : [] }
        var title: String {
            switch stage {
            case .baseline: option.title + deckText(" · 关闭时的对照", " · Baseline with setting off")
            case .trial: option.title + deckText(" · 首测", " · First test")
            case .confirmation: option.title + deckText(" · 复测", " · Retest")
            case .retained: option.title + deckText(" · 已保留", " · Kept")
            }
        }
    }

    /// A manual experiment is always the last layer. The existing search and
    /// its wins stay paused, so no later change can depend on this layer.
    struct Experiment: Codable, Equatable {
        let option: DeckTuneFEX
        let series: String
        // A trial saved before complete snapshots were introduced is stale.
        var snapshot: Snapshot?
        var activeSiblings: Set<DeckTuneFEX>?
        var approved = false
        var baseline: DeckTuneSample?
        var first: DeckTuneSample?
        var winner: DeckTuneSample?
        var misses = 0
        var running: UUID?

        func valid(in context: Context?, search: DeckTuneSearch) -> Bool {
            guard let context, context.bits == search.profile?.bits, context.series == series,
                  snapshot?.settings == context.snapshot.settings,
                  context.available.contains(option), (0...1).contains(misses),
                  search.hold, search.reference != nil, !search.capped,
                  search.choice == nil, search.confirmation == nil, search.approved == nil else { return false }
            guard let baseline else { return winner == nil && first == nil && activeSiblings == nil }
            guard activeSiblings != nil, baseline.source == search.source, baseline.exclusion == nil,
                  !(search.goal == .speed && baseline.nearCap) else { return false }
            guard let first else { return winner == nil }
            guard search.goal.compare(first, to: baseline) == .improved else { return false }
            return winner.map { search.goal.compare($0, to: baseline) == .improved } ?? true
        }

        var stage: Stage {
            if winner != nil { return .retained }
            if baseline == nil { return .baseline }
            return first == nil ? .trial : .confirmation
        }
        var expectedSiblings: Set<DeckTuneFEX> {
            activeSiblings ?? Set(DeckTuneFEX.allCases.filter { snapshot?.settings[$0.key] == .on })
        }
        var descriptor: Request { Request(option: option, stage: stage, series: series) }
        var request: Request? { stage.isTest && !approved ? nil : descriptor }
        var nextStep: String {
            let step: String
            switch stage {
            case .baseline: step = deckText("下次用此前配置测对照，不开启实验。", "The next run measures your previous settings with the test off.")
            case .trial: step = approved ? deckText("已确认下次试用。", "Next test confirmed.") : deckText("等待确认试用。", "Waiting for test confirmation.")
            case .confirmation: step = approved ? deckText("已确认下次复测。", "Retest confirmed.") : deckText("首次达标，等待确认复测。", "The first test met the goal. Confirm the retest.")
            case .retained: step = deckText("连续两次达标，只对此游戏生效。", "Met the goal twice in a row. Applies only to this game.")
            }
            return option.title + " · " + step
        }
    }
}

extension DeckTuneSearch {
    var canSelectFEX: Bool {
        enabled && reference != nil && !capped && fex == nil && activeRun == nil &&
            choice == nil && confirmation == nil && approved == nil && misses == 0
    }

    func needsFEXBaseline(_ context: DeckTuneFEX.Context) -> Bool {
        guard let current = context.translatorIdentity else { return false }
        return profile?.translatorIdentity != current
    }

    // The count and the expanded list must describe the same snapshot.
    // Reading the live FEX context can touch both the game and global files.
    struct TrialChoices {
        let ordinary: [DeckTuneOption]
        let manual: DeckTuneFEX.Context?
        var needsFEXBaseline = false
        var count: Int { ordinary.count + (manual?.available.count ?? 0) }
        var detail: String {
            guard let n = manual?.available.count, n > 0 else { return deckText("查看可选项、影响与已锁定的设置。", "Review available tests, their effects and locked settings.") }
            return ordinary.isEmpty ? deckText("可手选 \(n) 项 FEX 实验。", "FEX tests available by manual selection: \(n).") : deckText("普通试验 \(ordinary.count) 项，另有 \(n) 项 FEX 实验仅供手选。",
                    "Standard tests: \(ordinary.count). Manual FEX tests: \(n).")
        }
    }

    func trialChoices(fex context: @autoclosure () -> DeckTuneFEX.Context?) -> TrialChoices {
        guard canSelectFEX, let manual = context(), manual.bits == profile?.bits else {
            return TrialChoices(ordinary: candidates, manual: nil)
        }
        let stale = needsFEXBaseline(manual)
        return TrialChoices(ordinary: candidates, manual: stale ? nil : manual, needsFEXBaseline: stale)
    }

    mutating func judgeFEX(_ request: DeckTuneFEX.Request, sample: DeckTuneSample?,
                           siblings: Set<DeckTuneFEX>, verified: Bool, stable: Bool) -> (DeckTuneEvent.Result, String) {
        // Never continue the automatic queue on a manual trial's failure.
        hold = true
        guard var plan = fex, plan.option == request.option, plan.series == request.series,
              plan.stage == request.stage else {
            fex = nil
            return (.skipped, DeckTuneReason.fexChanged.archived)
        }
        guard stable else {
            fex = nil
            if !request.applies && !wins.isEmpty {
                enabled = false
                return (.stopped, DeckTuneReason.fexBaselineFailed.archived)
            }
            return (.rejected, DeckTuneReason.fexFailed.archived)
        }
        guard verified else {
            fex = nil
            return (.skipped, DeckTuneReason.fexUnverified.archived)
        }
        // A requested switch may be gated off by the module. Use the actual
        // control as the comparison, and reject unrequested activations.
        guard siblings.allSatisfy({ plan.snapshot?.settings[$0.key] == .on }),
              request.stage == .baseline || plan.activeSiblings == siblings else {
            fex = nil
            return (.skipped, DeckTuneReason.fexEnvironmentChanged.archived)
        }
        if request.stage == .retained { return (.retained, DeckTuneReason.fexKept.archived) }

        func miss(_ why: String) -> (DeckTuneEvent.Result, String) {
            plan.first = nil
            plan.misses += 1
            if plan.misses >= 2 {
                fex = nil
                return (.skipped, why + DeckTuneReason.fexCanceled.archived)
            }
            fex = plan
            return (.skipped, why)
        }
        guard let sample, sample.source == source else { return miss(DeckTuneReason.noFrameData.archived) }
        if let reason = sample.exclusion { return miss(reason) }
        guard let baseline = plan.baseline else {
            guard goal != .speed || !sample.nearCap else {
                fex = nil
                return (.skipped, DeckTuneReason.fexCapped.archived)
            }
            plan.baseline = sample
            plan.activeSiblings = siblings
            plan.misses = 0
            fex = plan
            return (.baseline, DeckTuneReason.fexMeasured.archived)
        }
        switch goal.compare(sample, to: baseline) {
        case .incomparable(let why): return miss(why)
        case .reject(let why):
            fex = nil
            return (.rejected, why + DeckTuneReason.fexReverted.archived)
        case .improved:
            plan.misses = 0
            guard let first = plan.first, goal.compare(first, to: baseline) == .improved else {
                plan.first = sample
                fex = plan
                return (.pending, DeckTuneReason.fexConfirm.archived)
            }
            plan.winner = sample
            fex = plan
            return (.accepted, DeckTuneReason.fexAccepted.archived)
        }
    }
}
