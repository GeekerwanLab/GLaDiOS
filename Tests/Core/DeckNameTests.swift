// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import XCTest
@testable import DeckCore

final class DeckNameTests: XCTestCase {
    func testFoldCoversEntireASCIIRange() {
        let ascii = String(decoding: Array(UInt8(0)...127), as: UTF8.self)
        XCTAssertEqual(DeckName.fold(ascii), "0123456789abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz")
        XCTAssertEqual(DeckName.fold("I\0V-2\r\n_DLC!"), "iv2dlc")
        XCTAssertEqual(DeckName.fold(" \t_!"), "")
    }

    func testMixedTitlesFoldWidthCaseAndCombiningMarks() {
        XCTAssertEqual(DeckName.fold("Cafe\u{301}－Ｓｔｒａße １２・星海"), "cafestrasse12星海")
        XCTAssertEqual(DeckName.fold("I\u{307}\0É_中٣"), "ie中٣")
    }

    func testCanonicalSubstringsInTitlesAndAliases() {
        var catalog = DeckCatalog()
        for (title, alias) in [("カ\u{3099}イド", "한글"), ("ガイド", "\u{1112}\u{1161}\u{11ab}글")] {
            catalog.update([DeckRecord(id: "a", title: title, aliases: [alias, "Straße タイトル"])])
            for text in ["ガイ", "カ\u{3099}イ", "ﾀｲ", "ＳＴＲＡＳＳＥ", "한", "\u{1112}\u{1161}\u{11ab}", "ガ 한"] {
                XCTAssertEqual(catalog.results(.init(text: text)), ["a"], text)
            }
            for text in ["カイ", "ガウ", "하", "ド한"] {
                XCTAssertTrue(catalog.results(.init(text: text)).isEmpty, text)
            }
        }
    }

    func testMixedHangulInTitlesAndAliasesAcrossRefreshes() {
        let mixed = "\u{BC14}\u{11B7}" // 밤 written as 바 plus the trailing jamo
        let decomposed = "\u{1107}\u{1161}\u{11B7}"
        let title = mixed + "\u{1107}\u{1161}\u{11B8}" // 밤밥
        var catalog = DeckCatalog()
        func check(_ row: DeckRecord) {
            XCTAssertTrue(catalog.update([row]))
            let name = DeckName(row)
            for warm in [false, true] {
                if warm { _ = catalog.results(.init()) }
                for text in [decomposed, mixed, "밤", "바", "\u{11B7}"] {
                    let expected = name.joined.contains(DeckName.fold(text)) ? [row.id] : []
                    XCTAssertEqual(catalog.results(.init(text: text), limit: 1), expected,
                                   "\(text.unicodeScalars.map(\.value))")
                }
            }
        }
        check(DeckRecord(id: "a", title: title))
        XCTAssertEqual(catalog.results(.init(text: decomposed)), ["a"])
        check(DeckRecord(id: "a", title: decomposed))
        check(DeckRecord(id: "a", title: "Echo"))
        check(DeckRecord(id: "a", title: "Echo", aliases: [title]))
        check(DeckRecord(id: "a", title: "Echo", aliases: [decomposed]))
        check(DeckRecord(id: "a", title: "Echo"))
        XCTAssertEqual(catalog.indexBuilds, 1)
        XCTAssertEqual(catalog.titleBuilds, 3)
    }

    func testEmbeddedControlsDoNotCreateAliasBoundaries() {
        let record = DeckRecord(id: "steam.123", title: "A\u{1f}B", aliases: ["星\0海", "123"])
        let name = DeckName(record)
        XCTAssertEqual(name.joined, "ab\u{1f}星海\u{1f}123")
        XCTAssertEqual(name.original, "A\u{1f}B\u{1f}星\0海\u{1f}123")
    }
}
