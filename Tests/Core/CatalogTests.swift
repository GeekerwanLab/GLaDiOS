// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import DeckCore

final class CatalogTests: XCTestCase {
    func testDownloadIndexUsesLiveIDs() {
        let keys = ["steam.4115450", "local.2358720", "steam.2358720", "steam.1044620"]
        var map = DeckTransferIndex()
        map.rebuild(keys, steamID: DeckTransferIndex.steamID)
        XCTAssertEqual(map[2358720], 2)
        XCTAssertEqual(map[4115450], 0)
        XCTAssertNil(map[760])
        map.rebuild(Array(keys.reversed()), steamID: DeckTransferIndex.steamID)
        XCTAssertEqual(map[2358720], 1)
        for invalid in ["steam.", "steam.+1", "steam.01", "steam.0", "steam.4294967296", "steam.-1",
                        "local.2358720", "steam.2358720.xyz", "2358720", ""] {
            XCTAssertNil(DeckTransferIndex.steamID(invalid))
        }
    }
    private let game = DeckRecord(id: "steam.4115450", title:"影之刃零", aliases:["Phantom Blade Zero", "4115450"], availability:.ready, played: Date(timeIntervalSince1970: 8), minutes: 45, bytes: 200)
    private let game2 = DeckRecord(id:"a", title:"星海", aliases:["Sträßé", "2001"], source:"local", availability:.update, added:21, bytes: 500)
    private let game3 = DeckRecord(id:"cloud", title:"Silver Echo II!", aliases:["銀色回聲"], availability:.queued, played: Date(timeIntervalSince1970: 12), minutes: 178, is32Bit:true)

    func testChineseAndEnglish() {
        var c = DeckCatalog()
        XCTAssertTrue(c.update([game,game2,game3]))
        for key in ["影之刃零", "影之刃", "ＰＨＡＮＴＯＭ", "Phantom  刃", "4115450", "零 41", "Phantom-BLADE", "BladeZero"] {
            XCTAssertEqual(c.results(DeckQuery(text:key)), [game.id],key)
        }
        XCTAssertEqual(c.results(DeckQuery(text:"STRASSE")), ["a"])
        XCTAssertEqual(c.results(DeckQuery(text:"!")), ["cloud"])
        XCTAssertTrue(c.results(DeckQuery(text:"零Phantom")).isEmpty)
        XCTAssertEqual(c.results(DeckQuery(text:"銀色")), ["cloud"])
        XCTAssertEqual(c.results(DeckQuery(text:"s")), ["cloud","a"])
        XCTAssertTrue(c.results(DeckQuery(text:"not-found")).isEmpty)
    }

    func testInstalledWithoutPlayHistory() {
        let rows = [
            DeckRecord(id:"local.1", title:"Twin", source:"local", availability:.ready, bytes:100),
            DeckRecord(id:"steam.1", title:"Twin", availability:.ready, minutes:1, bytes:300),
            DeckRecord(id:"date", title:"Twin", availability:.ready, played:Date(timeIntervalSince1970:1)),
            DeckRecord(id:"update", title:"一", aliases:["Twin"], availability:.update, bytes:200),
            DeckRecord(id:"repair", title:"Two", availability:.damaged, is32Bit:true),
            DeckRecord(id:"desktop", title:"Desktop", source:"local", availability:.ready, isWindowsDesktop:true),
            DeckRecord(id:"queued", title:"Twin", availability:.queued, bytes:500),
            DeckRecord(id:"cloud", title:"Twin", bytes:600)
        ]
        var catalog = DeckCatalog()
        catalog.update(rows)
        var query = DeckQuery(scope:.installed, order:.size, noPlayHistory:true)
        XCTAssertEqual(catalog.results(query), ["update","local.1","repair"])
        for order in DeckOrder.allCases {
            query.order = order
            let before = catalog.results(DeckQuery(scope:.installed, order:order))
            let expected = before.filter { ["local.1","update","repair"].contains($0) }
            XCTAssertEqual(catalog.results(query), expected)
            XCTAssertEqual(catalog.results(query, limit:1), Array(expected.prefix(1)))
        }
        query.order = .size
        query.hide32Bit = true
        XCTAssertEqual(catalog.results(query), ["update","local.1"])
        query.source = "steam"
        query.text = "Ｔｗｉｎ"
        XCTAssertEqual(catalog.results(query), ["update"])
        query.noPlayHistory = false
        XCTAssertEqual(Set(catalog.results(query)), ["date","steam.1","update"])
        query.noPlayHistory = true
        query.clearFilters()
        XCTAssertEqual(query, DeckQuery(text:"Ｔｗｉｎ", scope:.installed, order:.size))
        XCTAssertEqual(catalog.results(query), ["steam.1","update","local.1","date"])
    }

    func testNoHistoryRequiresBothEmptyFieldsAndStaysInInstalled() {
        var catalog = DeckCatalog()
        var query = DeckQuery(scope:.installed)
        query.noPlayHistory = true
        XCTAssertTrue(query.hasFilters)
        var row = DeckRecord(id:"one", title:"One", availability:.ready)
        for stamp in [0.0, -1, .nan, .infinity, -.infinity] {
            row.played = Date(timeIntervalSince1970:stamp)
            catalog.update([row])
            XCTAssertTrue(catalog.results(query).isEmpty)
        }
        row.played = nil
        for minutes in [-1, 1, Int.max, 0] {
            row.minutes = minutes
            catalog.update([row])
            XCTAssertEqual(catalog.results(query), minutes == 0 ? ["one"] : [])
        }
        for scope in DeckScope.allCases where scope != .installed {
            query.select(scope:scope)
            XCTAssertFalse(query.hasFilters)
            query.noPlayHistory = true // stale action from the old sheet
            XCTAssertFalse(query.noPlayHistory)
            query.select(scope:.installed)
            XCTAssertFalse(query.noPlayHistory)
            query.noPlayHistory = true
        }
        // A hidden time sentinel must not disturb the name tie-break or a result limit.
        let rows = [DeckRecord(id:"z",title:"Twin",availability:.ready),
                    DeckRecord(id:"s",title:"Twin",availability:.ready,played:.distantPast),
                    DeckRecord(id:"a",title:"Twin",availability:.ready)]
        catalog.update(rows)
        for term in ["","Twin"] {
            query.text = term
            XCTAssertEqual(catalog.results(query,limit:1), ["a"])
            XCTAssertEqual(catalog.results(query), ["a","z"])
        }
        query.select(collection:"weekend")
        XCTAssertFalse(query.noPlayHistory)
    }

    func testRefreshAndInvalidation() {
        var c = DeckCatalog()
        _=c.update([game,game2,game3])
        let revision=c.revision
        XCTAssertFalse(c.update([game,game2,game3,game]))
        XCTAssertEqual(c.revision,revision)
        XCTAssertEqual(c.installed,2)
        XCTAssertEqual(c.needsAttention,1)
        XCTAssertEqual(c.results(.init()), ["cloud",game.id,"a"])
        XCTAssertEqual(c.results(.init(order:.size)), ["a",game.id,"cloud"])
        var x=game
        x.bytes=1000
        x.minutes=500
        x.played=Date(timeIntervalSince1970:90)
        _=c.update([x,game2,game3])
        XCTAssertEqual(c.nameBuilds,3)
        XCTAssertEqual(c.indexBuilds,1)
        XCTAssertEqual(c.results(.init(order:.size)).first,game.id)
        XCTAssertEqual(c.results(.init()).first,game.id)
        XCTAssertEqual(c.results(.init(order:.hours)).first,game.id)
        x.title="新名字"
        _=c.update([game2,x])
        XCTAssertEqual(c.nameBuilds,4)
        XCTAssertNil(c["cloud"])
        XCTAssertTrue(c.results(.init(text:"影之刃")).isEmpty)
        XCTAssertEqual(c.results(.init(text:"新名字")),[game.id])
        _=c.update([])
        XCTAssertTrue(c.results(.init()).isEmpty)
    }

    func testMetadataRefreshReusesNamesAndRejectsChangedIDSequences() {
        var catalog = DeckCatalog()
        var rows = [game, game2, game3]
        catalog.update(rows)
        for order in DeckOrder.allCases { _ = catalog.results(.init(order: order)) }
        let original = catalog
        rows[0].source = "custom"
        rows[0].availability = .cloud
        rows[0].conflict = true
        rows[2].minutes = 0
        XCTAssertTrue(catalog.update(rows))
        XCTAssertEqual(catalog[game.id], rows[0])
        XCTAssertEqual(original[game.id], game)
        XCTAssertEqual(catalog.installed, 1)
        XCTAssertEqual(catalog.needsAttention, 2)
        XCTAssertEqual(catalog.sources, ["custom", "local", "steam"])
        XCTAssertEqual(catalog.results(.init(order: .hours)).first, game.id)
        XCTAssertEqual(catalog.nameBuilds, 3)
        XCTAssertEqual(catalog.indexBuilds, 1)
        XCTAssertEqual(catalog.titleBuilds, 1)
        XCTAssertTrue(catalog.update([rows[0], game, DeckRecord(id: "", title: "Empty")]))
        XCTAssertEqual(catalog.records, [rows[0]])
        XCTAssertEqual(catalog.indexByID, [game.id: 0])
        XCTAssertTrue(catalog.results(.init(text: "星海")).isEmpty)
    }

    func testSearchTermOrderAndIndependentCountUpdates() {
        var rows = (0..<64).map { DeckRecord(id: String($0), title: "World \($0)") }
        rows[42].aliases = ["海洋"]
        rows[17].aliases = ["海洋"]
        var catalog = DeckCatalog()
        catalog.update(rows)
        for order in DeckOrder.allCases {
            let all = catalog.results(.init(order: order))
            let first = Array(all.filter { $0 == "17" || $0 == "42" }.prefix(1))
            for text in ["world 海洋", "海洋 world", "world 海洋 WORLD"] {
                XCTAssertEqual(catalog.results(.init(text: text, order: order), limit: 1), first)
            }
            XCTAssertTrue(catalog.results(.init(text: "world 海洋 missing", order: order)).isEmpty)
        }
        rows[17].conflict = true
        catalog.update(rows)
        XCTAssertEqual(catalog.needsAttention, 1)
        XCTAssertEqual(catalog.installed, 0)
        rows[42].source = "local"
        catalog.update(rows)
        XCTAssertEqual(catalog.sources, ["local", "steam"])
        XCTAssertEqual(catalog.needsAttention, 1)
        rows[42].source = "steam"
        rows[17].availability = .ready
        rows[17].conflict = false
        catalog.update(rows)
        XCTAssertEqual(catalog.sources, ["steam"])
        XCTAssertEqual(catalog.installed, 1)
        XCTAssertEqual(catalog.needsAttention, 0)
    }

    func testAliasEditsPreserveSharedGramsAndTitleOrder() {
        var rows = [
            DeckRecord(id: "b", title: "Game 2", aliases: ["Game", "星海", "星海物語!"]),
            DeckRecord(id: "a", title: "Game 2", aliases: ["Sträßé"]),
            DeckRecord(id: "c", title: "Game 10", aliases: ["Sträßé"])
        ]
        var catalog = DeckCatalog()
        catalog.update(rows)
        for order in DeckOrder.allCases {
            XCTAssertEqual(catalog.results(.init(order: order)), ["a", "b", "c"])
        }

        rows[0].aliases = ["星海", "STRASSE", "リバース"]
        XCTAssertTrue(catalog.update(rows))
        XCTAssertEqual(catalog.nameBuilds, 4)
        XCTAssertEqual(catalog.results(.init(text: "game")), ["a", "b", "c"])
        XCTAssertEqual(catalog.results(.init(text: "星海 ＳＴＲＡＳＳＥ")), ["b"])
        XCTAssertEqual(catalog.results(.init(text: "リバース")), ["b"])
        XCTAssertTrue(catalog.results(.init(text: "物語")).isEmpty)
        XCTAssertTrue(catalog.results(.init(text: "海strasse")).isEmpty)
        XCTAssertTrue(catalog.results(.init(text: "!")).isEmpty)

        rows[0].aliases = ["Sträßé!", "STRASSE"]
        rows[1].aliases = []
        XCTAssertTrue(catalog.update(rows))
        XCTAssertEqual(catalog.results(.init(text: "strasse")), ["b", "c"])
        XCTAssertEqual(catalog.results(.init(text: "!")), ["b"])
        XCTAssertTrue(catalog.results(.init(text: "星海")).isEmpty)
        XCTAssertEqual(catalog.indexBuilds, 1)
        XCTAssertEqual(catalog.titleBuilds, 1)
    }

    func testCanonicalSpellingsRefreshCachedOrdersAndSearch() {
        let original = DeckRecord(id: "b", title: "Café")
        var changed = original
        changed.title = "Cafe\u{301}"
        // Put the edited ID between two ties so either collation direction is visible.
        var peer = DeckRecord(id: "a", title: original.title, aliases: ["ガ"])
        let last = DeckRecord(id: "c", title: original.title)
        var catalog = DeckCatalog()
        func check(_ row: DeckRecord, extra: [DeckRecord] = [], line: UInt = #line) {
            let rows = [row, peer, last] + extra
            var fresh = DeckCatalog()
            fresh.update(rows)
            XCTAssertTrue(catalog.update(rows), line: line)
            XCTAssertEqual(catalog[row.id].map { Array($0.title.utf8) }, Array(row.title.utf8), line: line)
            for order in DeckOrder.allCases {
                let query = DeckQuery(order: order)
                XCTAssertEqual(catalog.results(query), fresh.results(query), "\(order)", line: line)
            }
            XCTAssertFalse(catalog.update(rows), line: line)
        }
        check(original)
        check(changed)
        check(original, extra: [changed, DeckRecord(id: "", title: "")])
        peer.aliases.append("new")
        check(changed)
        XCTAssertEqual(catalog.results(.init(text: "new")), [peer.id])
        XCTAssertEqual(catalog.titleBuilds, 4)

        peer.aliases[0] = "カ\u{3099}"
        check(changed)
        XCTAssertEqual(catalog[peer.id]?.aliases.first.map { Array($0.utf8) }, Array(peer.aliases[0].utf8))
        XCTAssertEqual(catalog.results(.init(text: peer.aliases[0])), [peer.id])
        XCTAssertEqual(catalog.titleBuilds, 4)
    }

    func testCombinedRefreshInvalidatesCachedOrdersAndOffsets() {
        var rows = ["b", "a", "c"].map { DeckRecord(id: $0, title: "Echo") }
        var catalog = DeckCatalog()
        func check(_ expected: [String]) {
            XCTAssertTrue(catalog.update(rows))
            for order in DeckOrder.allCases {
                XCTAssertEqual(catalog.results(.init(order: order)), expected)
                XCTAssertEqual(catalog.results(.init(text: "echo", order: order), limit: 2), Array(expected.prefix(2)))
            }
        }
        check(["a", "b", "c"])
        rows[2].aliases = ["回聲"]
        rows[2].minutes = 12
        rows[2].added = 9
        rows[2].bytes = 42
        rows[2].availability = .ready
        catalog.update(rows)
        for order in DeckOrder.allCases {
            let expected = order == .title ? ["a", "b", "c"] : ["c", "a", "b"]
            XCTAssertEqual(catalog.results(.init(order: order)), expected)
        }
        XCTAssertEqual(catalog.titleBuilds, 1)
        rows[2] = DeckRecord(id: "c", title: "Early Echo", aliases: ["回聲"])
        check(["c", "a", "b"])
        rows[0].title = "A Echo"
        check(["b", "c", "a"])
        rows.swapAt(0, 2)
        rows[0].aliases = ["新回聲"]
        check(["b", "c", "a"])
        XCTAssertEqual(catalog.results(.init(text: "新回聲")), ["c"])
        rows.removeFirst()
        rows.append(DeckRecord(id: "d", title: "Echo", aliases: ["復刻"]))
        check(["b", "a", "d"])
        XCTAssertTrue(catalog.results(.init(text: "回聲")).isEmpty)
        XCTAssertEqual(catalog.results(.init(text: "復刻")), ["d"])
    }

    func testBroadSearchLimitsAfterExactMatchAndFilters() {
        let states: [DeckRecord.Availability] = [.queued, .cloud, .ready, .damaged, .update]
        var rows: [DeckRecord] = []
        for i in 0..<40 {
            rows.append(DeckRecord(id: String(i), title: "Game \(40 - i)", source: i % 3 == 0 ? "local" : "steam",
                                   availability: states[i % states.count], played: i % 2 == 0 ? .distantFuture : nil,
                                   minutes: i % 7, added: i, bytes: Int64(i % 8), is32Bit: i % 7 == 0,
                                   hasMacVersion: i % 4 == 0, conflict: i % 6 == 0))
        }
        var catalog = DeckCatalog()
        catalog.update(rows)
        for order in DeckOrder.allCases { _ = catalog.results(.init(order: order)) }
        // "ab" and "bc" in separate aliases produce candidates but not hits.
        var matches = Set<String>()
        for i in rows.indices {
            if i % 4 == 1 { continue }
            rows[i].aliases = i % 6 == 0 ? ["ab", "bc"] : ["ABC"]
            if i % 6 != 0 { matches.insert(rows[i].id) }
        }
        catalog.update(rows)
        XCTAssertEqual(catalog.indexBuilds, 2)
        XCTAssertEqual(catalog.titleBuilds, 1)
        let pinned = Set(rows.prefix(25).map(\.id))
        let members = Set(rows.dropFirst(8).map(\.id))
        for order in DeckOrder.allCases {
            for scope in DeckScope.allCases {
                var query = DeckQuery(scope: scope, order: order, source: "steam", collection: "test", hide32Bit: true)
                let expected = catalog.results(query, pinned: pinned, memberIDs: members).filter(matches.contains)
                query.text = "abc"
                for limit in [-1, 0, 1, 3, 50] {
                    XCTAssertEqual(catalog.results(query, pinned: pinned, memberIDs: members, limit: limit),
                                   Array(expected.prefix(max(0, limit))), "\(order) \(scope) \(limit)")
                }
            }
        }
    }

    func testNarrowSearchAndFullOrdersAfterInstallAndFavoriteChanges() {
        let a = "local.7", b = "steam.7", c = "steam.8", d = "steam.9"
        let time = Date(timeIntervalSince1970: 12)
        let names = ["星海", "Cafe\u{301}"]
        var rows = [
            DeckRecord(id: d, title: "Game 10", aliases: names, minutes: 2, added: 9),
            DeckRecord(id: c, title: "Game 2", aliases: names, availability: .ready, minutes: 5, bytes: 2),
            DeckRecord(id: b, title: "Game 1", aliases: names, availability: .update, played: time, added: 9, bytes: 1),
            DeckRecord(id: a, title: "Game 1", aliases: names, source: "local", played: time, minutes: 5, bytes: 2)
        ]
        // The alias postings cover less than half the catalog even after warming all orders.
        for i in 0..<6 { rows.append(DeckRecord(id: "other.\(i)", title: "Other \(i)")) }
        var catalog = DeckCatalog()
        var pinned: Set<String> = [a, b, d]
        func check(_ recent: [String]) {
            XCTAssertTrue(catalog.update(rows))
            let expected: [DeckOrder: [String]] = [
                .recent: recent, .title: [a, b, c, d], .hours: [a, c, d, b],
                .added: [b, d, a, c], .size: [a, c, b, d]
            ]
            for order in DeckOrder.allCases {
                let ids = expected[order]!
                let full = catalog.results(.init(order: order), memberIDs: [a, b, c, d])
                XCTAssertEqual(full, ids)
                for text in ["星", "星海", "星海 CAFÉ", "星海", "ＣＡＦＥ"] {
                    var query = DeckQuery(text: text, order: order)
                    XCTAssertEqual(catalog.results(query), ids)
                    query.scope = .pinned
                    XCTAssertEqual(catalog.results(query, pinned: pinned, limit: 2),
                                   Array(ids.filter(pinned.contains).prefix(2)))
                }
            }
        }
        check([b, a, c, d])
        rows[3].availability = .ready
        pinned = [b, c, d]
        check([a, b, c, d])
        XCTAssertEqual(catalog.indexBuilds, 1)
        XCTAssertEqual(catalog.titleBuilds, 1)
    }

    func testRecentOrderReusesTitleTiesAcrossInstallAndDateChanges() {
        let date = Date(timeIntervalSince1970: 0)
        var rows = [
            DeckRecord(id: "z", title: "Echo 2", availability: .queued),
            DeckRecord(id: "b", title: "Echo 2", availability: .update),
            DeckRecord(id: "a", title: "Echo 2", availability: .damaged),
            DeckRecord(id: "d", title: "Echo 10", availability: .ready, played: date),
            DeckRecord(id: "e", title: "Echo 1", played: date),
            DeckRecord(id: "c", title: "Echo 10")
        ]
        var catalog = DeckCatalog()
        func check(_ expected: [String], line: UInt = #line) {
            XCTAssertTrue(catalog.update(rows), line: line)
            XCTAssertEqual(catalog.results(.init(), limit: 3), Array(expected.prefix(3)), line: line)
            XCTAssertEqual(catalog.results(.init()), expected, line: line)
            XCTAssertEqual(catalog.results(.init(text: "echo")), expected, line: line)
        }
        check(["d", "e", "a", "b", "z", "c"])
        rows[0].availability = .ready
        rows[1].availability = .cloud
        check(["d", "e", "a", "z", "b", "c"])
        rows[3].played = nil
        rows[4].played = nil
        check(["a", "z", "d", "e", "b", "c"])
        // Move in both directions across the half-dated threshold.
        for i in [1, 2, 5] { rows[i].played = date }
        check(["a", "b", "c", "z", "d", "e"])
        rows[4].played = date
        check(["a", "e", "b", "c", "z", "d"])
        rows[4].played = nil
        check(["a", "b", "c", "z", "d", "e"])
        for i in rows.indices { rows[i].played = date }
        rows[5].played = date.addingTimeInterval(1)
        check(["c", "a", "z", "d", "e", "b"])
        XCTAssertEqual(catalog.titleBuilds, 1)
    }

    func testRecentOrderKeepsDatesEarlierThanTheFallbackBehindUndatedRows() {
        var catalog = DeckCatalog()
        catalog.update([
            DeckRecord(id: "old", title: "Echo 1", availability: .ready,
                       played: Date.distantPast.addingTimeInterval(-1)),
            DeckRecord(id: "new", title: "Echo 2", played: Date(timeIntervalSince1970: -1)),
            DeckRecord(id: "cloud", title: "Echo 3"),
            DeckRecord(id: "ready", title: "Echo 4", availability: .ready)
        ])
        XCTAssertEqual(catalog.results(.init()), ["new", "ready", "cloud", "old"])
        XCTAssertEqual(catalog.results(.init(text: "echo"), limit: 2), ["new", "ready"])
    }

    func testBroadSearchKeepsTieBreakWhenMissingValuesAndSentinelsCoexist() {
        var catalog = DeckCatalog()
        catalog.update([
            DeckRecord(id: "z", title: "Echo"),
            DeckRecord(id: "m", title: "Echo", played: .distantPast, added: .min, bytes: -1),
            DeckRecord(id: "a", title: "Echo")
        ])
        for order in [DeckOrder.recent, .added, .size] {
            _ = catalog.results(.init(order: order))
            let query = DeckQuery(text: "echo", order: order)
            XCTAssertEqual(catalog.results(query, memberIDs: ["z", "a"], limit: 1), ["a"])
        }
    }

    func testNativeMacIncludesOwnedGamesAcrossInstallStates() {
        let scopes = DeckScope.allCases
        XCTAssertEqual(scopes.drop(while: { $0 != .pinned }).dropFirst().first, .nativeMac)
        XCTAssertEqual(DeckScope.nativeMac.title, DeckLanguage.isChinese ? "原生Mac游戏" : "Native Mac Games")

        let cloud = DeckRecord(id:"steam.1", title:"A", aliases:["Portal"], hasMacVersion:true)
        let installed = DeckRecord(id:"steam.2", title:"B", availability:.ready, hasMacVersion:true)
        let queued = DeckRecord(id:"steam.3", title:"C", availability:.queued, is32Bit:true, hasMacVersion:true)
        let windows = DeckRecord(id:"steam.4", title:"Portal Windows", availability:.ready)
        var catalog = DeckCatalog()
        catalog.update([windows, queued, cloud, installed])
        XCTAssertEqual(catalog.results(.init(scope:.nativeMac)), [installed.id, cloud.id, queued.id])
        XCTAssertEqual(catalog.results(.init(scope:.nativeMac, order:.title), limit:2), [cloud.id, installed.id])
        XCTAssertEqual(catalog.results(.init(text:"portal", scope:.nativeMac)), [cloud.id])
        XCTAssertEqual(catalog.results(.init(scope:.nativeMac, source:"steam", hide32Bit:true)), [installed.id, cloud.id])
        XCTAssertTrue(catalog.results(.init(scope:.nativeMac, source:"local")).isEmpty)
        XCTAssertEqual(catalog.results(.init(scope:.pinned), pinned:[windows.id]), [windows.id])
    }

    func testFilterOnlyRefreshReusesSearchIndex() {
        var catalog = DeckCatalog()
        var row = DeckRecord(id:"steam.5", title:"Example")
        let query = DeckQuery(text:"example", scope:.nativeMac)
        catalog.update([row])
        XCTAssertTrue(catalog.results(query).isEmpty)
        row.hasMacVersion = true
        XCTAssertTrue(catalog.update([row]))
        XCTAssertEqual(catalog.results(query), [row.id])
        row.hasMacVersion = false
        XCTAssertTrue(catalog.update([row]))
        XCTAssertTrue(catalog.results(query).isEmpty)
        row.is32Bit = true
        XCTAssertTrue(catalog.update([row]))
        XCTAssertTrue(catalog.results(.init(hide32Bit: true)).isEmpty)
        XCTAssertEqual(catalog.indexBuilds, 1)
        XCTAssertEqual(catalog.titleBuilds, 1)
    }

    func testSelections() {
        var c=DeckCatalog()
        _=c.update([game,game2,game3])
        XCTAssertEqual(c.results(.init(scope:.installed)), [game.id,"a"])
        XCTAssertEqual(c.results(.init(scope:.needsAttention)), ["a"])
        XCTAssertEqual(c.results(.init(scope:.recentlyPlayed)), ["cloud",game.id])
        XCTAssertEqual(c.results(.init(scope:.downloading)), ["cloud"])
        XCTAssertEqual(c.results(.init(order:.added)).first,"a")
        XCTAssertEqual(c.results(.init(source:"local")),["a"])
        XCTAssertEqual(c.results(.init(scope:.pinned),pinned:["a","cloud","missing"]),["cloud","a"])
        XCTAssertEqual(c.results(.init(hide32Bit:true),memberIDs:[game.id,"cloud"]),[game.id])
        XCTAssertEqual(c.results(.init(text:"o"),limit:1),["cloud"])
        XCTAssertTrue(c.results(.init(),limit:0).isEmpty)
    }
}
