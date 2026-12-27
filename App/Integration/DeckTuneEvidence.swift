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
    // CPUFeatures.cpp passes the three unsigned bitfields directly to fmt.
    // The scanner matches substrings. Match a whole known record to distinguish
    // the digits from longer values, other keys and the trailing opt-in flag.
    private static let instructionRows = (0..<8).map { mask in
        [DeckTuneOption.instructions.receipt +
            "\(mask & 1) FRINTTS=\((mask >> 1) & 1) RPRES=\((mask >> 2) & 1) (MADEIRA_FEX_APPLE_FEATURES=1)"]
    }
    private static let refusedHelpers = ["[eco-native] madeira-bcd", "refused"]
    private static let refusedHints = ["[sched] hints given:", "refused"]

    var signals: [AutoTuneSignal] {
        var items = [[Self.dx12], [DeckTuneOption.mapping.receipt], [Self.unmap]]
        if profile.bits == 64 {
            items += Self.instructions.map { [Self.host, ",\($0)=1,"] }
        }
        for option in options {
            items.append([AutoTune.echo(option.line)])
            switch option {
            case .instructions:
                items.append([option.receipt])
                items += Self.instructionRows
            case .helpers: items += [[option.receipt], Self.refusedHelpers]
            case .hints: items += [[option.receipt], Self.refusedHints]
            case .mapping: break // The DXMT route is checked for every session.
            default: items.append([option.receipt])
            }
        }
        if let fex { items += FEXSignals(fex, bits: profile.bits).items }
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
        if fex == nil && options.isEmpty && (hits[[Self.unmap]] ?? 0) >= 128 { profile.frequentUnmaps = true }

        guard !seen(Self.refusedHelpers), !seen(Self.refusedHints) else { return false }
        for option in options {
            guard seen([AutoTune.echo(option.line)]) else { return false }
            if option == .instructions {
                let total = hits[[option.receipt]] ?? 0
                guard total > 0, let mask = Self.instructionRows.firstIndex(where: { hits[$0] == total }),
                      Self.instructions.enumerated().contains(where: { index, name in
                          mask & (1 << index) != 0 && seen([Self.host, ",\(name)=1,"])
                      }) else { return false }
            } else if !seen([option.receipt]) { return false }
        }
        if let fex {
            guard let active = FEXSignals(fex, bits: profile.bits).siblings(hits) else { return false }
            if let expectedFEX {
                guard fex.applies ? active == expectedFEX : active.isSubset(of: expectedFEX) else { return false }
            }
            activeFEX = active
        }
        return true
    }
}

/// Do not combine a request from the game with an activation from another
/// architecture. GLaDiOS logs comparisons as booleans. The host feature
/// messages instead print unsigned bitfields, including AFP, as digits.
private struct FEXSignals {
    let request: DeckTuneFEX.Request
    let bits: Int
    init(_ request: DeckTuneFEX.Request, bits: Int) {
        self.request = request
        self.bits = bits
    }

    // The scanner counts substrings. Recognize complete boolean tuples so
    // repeated records must agree on every field, including the other switches.
    private struct Group {
        let prefix: String
        let options: [DeckTuneFEX]
        let rows: [[String]]

        init(_ prefix: String, _ fields: [(DeckTuneFEX, String)]) {
            self.prefix = prefix + fields[0].1 + "="
            options = fields.map { $0.0 }
            rows = (0..<(1 << fields.count)).map { mask in
                let values = fields.enumerated().map { index, field in
                    field.1 + (mask & (1 << index) != 0 ? "=true" : "=false")
                }
                return [prefix + values.joined(separator: " ")]
            }
        }
    }

    private static let ec = [
        Group("GLaDiOS: ", [(.scalar, "scalar fold"), (.bitfields, "bitfields"), (.simd, "simd"), (.lea, "lea")]),
        Group("GLaDiOS: ", [(.branchMoves, "branch moves"), (.setCC, "setcc")])
    ]
    private static let wow = [
        Group("GLaDiOS: WoW64 ", [(.bitfields, "bitfields"), (.simd, "simd"), (.scalar, "scalar")])
    ]
    private var groups: [Group] { bits == 32 ? Self.wow : Self.ec }

    private var echo: String { AutoTune.echo(request.option.line) }
    private var gameKey: String { String(echo.dropLast()) }
    private var globalKey: String { "[madeira-env] ml1062 " + String(request.option.key.dropFirst(4)) + "=" }

    // ARM64EC may disable AFP on a chip that reports hardware support.
    // WoW64 only clears it on an explicit negative probe.
    private var probe: String {
        bits == 32 ? "[WineProc] FEX host feature probe: AFP=" : "FEX: ml1231 iOS ARM64EC host features:"
    }
    private var noAFP: [String] {
        if bits == 32 { return [probe + "0,"] }
        // Only the module's effective value counts, never AFP=0 nested in
        // its parenthesized hardware probe (or a similarly named feature).
        return [probe + " LRCPC2=0 AFP=0 (probe ", probe + " LRCPC2=1 AFP=0 (probe "]
    }

    var items: [[String]] {
        var result = [[gameKey], [echo], [globalKey]]
        for group in groups { result += [[group.prefix]] + group.rows }
        if request.option == .scalar { result += [[probe]] + noAFP.map { [$0] } }
        return result
    }

    func siblings(_ hits: [[String]: Int]) -> Set<DeckTuneFEX>? {
        func count(_ key: String) -> Int { hits[[key]] ?? 0 }
        guard request.option.supports(bits), count(globalKey) == 0,
              count(gameKey) == (request.applies ? 1 : 0),
              !request.applies || count(echo) == 1 else { return nil }
        // Each ARM64EC context emits both records. A truncated companion
        // group leaves its switches unknown, even when the target is clear.
        var active = Set<DeckTuneFEX>()
        let total = count(groups[0].prefix)
        guard total > 0 else { return nil }
        for group in groups {
            guard count(group.prefix) == total else { return nil }
            let matches = group.rows.indices.filter { (hits[group.rows[$0]] ?? 0) != 0 }
            guard matches.count == 1, let mask = matches.first, hits[group.rows[mask]] == total else { return nil }
            for (index, option) in group.options.enumerated() where mask & (1 << index) != 0 {
                active.insert(option)
            }
        }
        guard active.contains(request.option) == request.applies else { return nil }
        active.remove(request.option)
        if request.option == .scalar {
            let total = count(probe)
            // The control needs evidence of AFP being off. An enabled fold
            // already proves eligibility, but conflicting records invalidate it.
            guard (request.applies || total > 0),
                  noAFP.reduce(0, { $0 + count($1) }) == total else { return nil }
        }
        return active
    }
}
#endif
