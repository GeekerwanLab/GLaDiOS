// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

/// All evidence comes from the existing streaming scan. Both the config echo
/// and a runtime consumer are required, in this launch only. A renderer in an
/// earlier session, a requested switch or a refused hint is not a receipt.
extension DeckTuneRun {
    private static let dx12 = "[madeira-d3d12] command queue: type"
    private static let unmap = "[iOS-xrem] via=section tracker="
    private static let host = "[WineProc] FEX host feature probe:"
    private static let instructions = ["CSSC", "FRINTTS", "RPRES"]
    private static let refusedHelpers = ["[eco-native] madeira-bcd", "refused"]
    private static let refusedHints = ["[sched] hints given:", "refused"]

    var signals: [AutoTuneSignal] {
        var items = [[Self.dx12], [DeckTuneOption.mapping.receipt], [Self.unmap]]
        if profile.bits == 64 {
            items += Self.instructions.map { [Self.host, ",\($0)=1,"] }
        }
        for option in applied {
            items.append([AutoTune.echo(option.line)])
            switch option {
            case .instructions:
                items += Self.instructions.map { [option.receipt, $0 + "=true"] }
            case .helpers: items += [[option.receipt], Self.refusedHelpers]
            case .hints: items += [[option.receipt], Self.refusedHints]
            case .mapping: break // The DXMT route is checked for every session.
            default: items.append([option.receipt])
            }
        }
        return items.map { AutoTuneSignal(has: $0, sinceLaunch: true) }
    }

    mutating func check(_ counts: ArraySlice<Int>) -> Bool {
        let items = signals.map(\.has)
        guard counts.count == items.count else { return false }
        let hits = Dictionary(zip(items, counts), uniquingKeysWith: max)
        func seen(_ keys: [String]) -> Bool { (hits[keys] ?? 0) > 0 }

        profile.observedDX12 = seen([Self.dx12])
        profile.dxmt9 = seen([DeckTuneOption.mapping.receipt])
        profile.appleFeatures = Self.instructions.contains { seen([Self.host, ",\($0)=1,"]) }
        // Learn workload hints from an unmodified baseline. A successful
        // section-skip trial directly reduces the old unmap count.
        if applied.isEmpty && (hits[[Self.unmap]] ?? 0) >= 128 { profile.frequentUnmaps = true }

        guard !seen(Self.refusedHelpers), !seen(Self.refusedHints) else { return false }
        for option in applied {
            guard seen([AutoTune.echo(option.line)]) else { return false }
            if option == .instructions {
                guard Self.instructions.contains(where: {
                    seen([Self.host, ",\($0)=1,"]) && seen([option.receipt, $0 + "=true"])
                }) else { return false }
            } else if !seen([option.receipt]) { return false }
        }
        return true
    }
}
#endif
