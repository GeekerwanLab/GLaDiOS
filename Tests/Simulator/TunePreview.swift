// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if IDECK_PREVIEW
import Foundation

/// Offline inputs exercise the production decision loop. Never ship test
/// rates or sample game profiles in an iOS build.
@MainActor enum DeckTunePreview {
    static let scenario = UserDefaults.standard.string(forKey: "DeckFactSample")
    static var bits: Int { scenario == "tuningFEX32" ? 32 : 64 }

    static var fexContext: DeckTuneFEX.Context? {
        guard scenario == "tuningFEX" || scenario == "tuningFEX32" else { return nil }
        return DeckTuneFEX.Context(build: "standard", series: DeckTuneFEX.reviewedSeries,
                                   bits: bits, keys: [])
    }

    static var state: DeckTuneSearch = {
        var search = DeckTuneSearch()
        guard scenario != "tuningEmpty" else { return search }
        search.source = .scene
        search.enabled = true
        var profile = DeckTuneProfile(fingerprint: "preview", resolution: "1280x720", bits: bits,
                                      processors: 6, api: "D3D12", keys: ["sched-hints"], cpuOverride: false)
        if scenario == "tuningReplaced" { profile.translatorIdentity = "previous" }
        profile.observedDX12 = true
        for i in 0..<3 {
            let run = search.prepare(profile, ask: false, repair: false)
            let sample = DeckTuneSample(source: .scene, seconds: 45, frames: [1620, 1890, 1908][i],
                                        p99: [40, 34, 33][i], p999: 67, worst: 107, stalls: 0, stallSeconds: 0,
                                        generated: 0, cap: 60, thermal: 1, lowPower: false, peakMB: 3700, limitMB: 6144,
                                        gpu: 80, busiestCore: 78, slices: [38, 42, 40, 37, 44, 43, 45, 47, 46])
            search.finish(run, sample: sample, played: true, compatible: true, verified: true)
        }
        return search
    }()

    static var tuning: BCDGameTuning {
        BCDGameTuning(on: true, status: deckText("上次运行无需兼容性修复。", "The last session needed no compatibility fixes."),
                      canUndo: state.latest != nil,
                      performance: state, performanceTranslator: scenario == "tuningReplaced" ? "current" : nil,
                      asksPerformance: scenario == "tuningAsk" || scenario == "tuningReplaced")
    }

    static var snapshot: [String]? {
        guard scenario?.hasPrefix("tuning") == true else { return nil }
        let approval = state.fex?.approved == true ? state.fex?.option.rawValue : state.approved?.rawValue
        let values = [state.enabled ? "on" : "off", state.goal.rawValue, state.source.rawValue,
                      approval ?? "-", state.hold ? "held" : "search",
                      String(state.kept.count)]
        guard fexContext != nil else { return values }
        return values + [state.fex?.option.rawValue ?? "-", state.fex?.stage.rawValue ?? "-"]
    }

    static func change(_ action: DeckTuneSearch.Action) throws {
        state.change(action)
        state.revision = UUID()
    }
}
#endif
