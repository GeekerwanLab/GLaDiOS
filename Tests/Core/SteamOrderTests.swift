// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class SteamOrderTests: XCTestCase {
    private struct Row: Identifiable, Equatable {
        let id: Int
        var name: String
        var installed: Bool?
        var minutes = 0
    }

    func testSteamReusesOrderButReadsNewRows() {
        var order = DeckSteamOrder()
        var names: [Int: String] = [:]
        var sorts = 0
        func refresh(_ rows: [Row]) -> [Row] {
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            let result = order.items(byID, previousNames: names, key: { ($0.name, $0.installed != nil) }) {
                sorts += 1
                return rows.sorted {
                    if ($0.installed != nil) != ($1.installed != nil) { return $0.installed != nil }
                    let comparison = $0.name.localizedStandardCompare($1.name)
                    return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
                }
            }
            names = byID.mapValues(\.name)
            return result
        }

        var a = Row(id: 20, name: "游戏 2", installed: false)
        var b = Row(id: 3, name: "游戏 2")
        let c = Row(id: 8, name: "游戏 10")
        XCTAssertEqual(refresh([b, c, a]), [a, b, c])
        a.installed = true
        b.minutes = 78
        XCTAssertEqual(refresh([c, a, b]), [a, b, c])
        XCTAssertEqual(sorts, 1)
        a.installed = nil
        XCTAssertEqual(refresh([a, b, c]), [b, a, c])
        b.name = "游戏 99"
        XCTAssertEqual(refresh([a, b, c]), [a, c, b])
        let d = Row(id: 4, name: b.name)
        XCTAssertEqual(refresh([a, c, d]), [a, c, d])
        XCTAssertEqual(sorts, 4)
        XCTAssertEqual(refresh([]), [])
        XCTAssertEqual(refresh([d]), [d])
        let composed = Row(id: 4, name: "Café")
        let decomposed = Row(id: 4, name: "Cafe\u{301}")
        _ = refresh([composed])
        let before = sorts
        _ = refresh([decomposed])
        XCTAssertEqual(sorts, before + 1)
    }

    func testMergedRenamePreservesInputTiesAndUsesOneTitlePass() {
        var order = DeckSteamOrder()
        var input = ["Game 10", "游戏 2", "Café", "Twin", "Game 2", "Twin"].enumerated().map {
            Row(id: $0.offset % 2, name: $0.element, minutes: $0.offset)
        }
        func check(line: UInt = #line) {
            var games = input
            var reads = 0
            order.sort(&games) { reads += 1; return $0.name }
            let expected = input.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            XCTAssertEqual(games, expected, line: line)
            XCTAssertEqual(reads, input.count, line: line)
        }
        check()
        for (i, title) in [(0, "Twin"), (4, "Twin"), (5, "A"), (1, "游戏 20"), (2, "Cafe\u{301}")] {
            input[i].name = title
            check()
        }
        input[0].name = "Zulu"
        input[5].name = "Alpha"
        check()
        input[5].minutes += 1
        check()
        input[5].name = "Twin"
        check()
    }

    func testMergedOrderKeepsTiesInCurrentInputOrder() {
        var order = DeckSteamOrder()
        func check(_ input: [Row]) {
            var games = input
            order.sort(&games, title: \.name)
            XCTAssertEqual(games, input.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        }

        let a = Row(id: 1, name: "Café", minutes: 8)
        let b = Row(id: 1, name: "Café", minutes: 15)
        let c = Row(id: 3, name: "中文")
        let d = Row(id: 2, name: "ゲーム 20")
        check([d, a, c, b])
        check([d, b, c, a])
        check([a, d, c, b])
        check([a, d, Row(id: 3, name: "ゲーム 3"), b])
        check([a, b])
        check([a, Row(id: 1, name: "Cafe\u{301}", minutes: 15)])
        check([a, b])
        check([])
        check([c, b, a])
    }
}
