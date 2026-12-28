import Foundation
import XCTest
@testable import DeckCore

final class CollectionsTests: XCTestCase {
    func testScopeAndCollectionSwitchPublishesOnlyCompleteQueries() {
        let pinned = DeckQuery(text: "Port", scope: .pinned, order: .size, source: "steam", hide32Bit: true)
        let folder = DeckQuery(text: "Port", order: .size, source: "steam", collection: "weekend", hide32Bit: true)
        var updates: [DeckQuery] = []
        var query = pinned {
            didSet { updates.append(query) }
        }

        query.select(collection: "weekend")
        query.select(scope: .pinned)
        XCTAssertEqual(updates, [folder, pinned])
    }

    func testInstalledOnlyKeepsTheCollectionAndOtherCriteria() {
        let rows = [
            DeckRecord(id:"cloud", title:"A", aliases:["quest"]),
            DeckRecord(id:"queued", title:"B", aliases:["quest"], availability:.queued),
            DeckRecord(id:"update", title:"C", aliases:["quest"], availability:.update, minutes:15),
            DeckRecord(id:"ready", title:"D", aliases:["quest"], availability:.ready, minutes:25),
            DeckRecord(id:"broken", title:"E", aliases:["quest"], availability:.damaged),
            DeckRecord(id:"outside", title:"F", aliases:["quest"], availability:.ready),
            DeckRecord(id:"local", title:"G", aliases:["quest"], source:"local", availability:.ready),
            DeckRecord(id:"32", title:"H", aliases:["quest"], availability:.ready, is32Bit:true),
            DeckRecord(id:"other", title:"I", availability:.ready)
        ]
        var catalog = DeckCatalog()
        catalog.update(rows)
        let members = Set(rows.map(\.id)).subtracting(["outside"])
        for order in DeckOrder.allCases {
            var query = DeckQuery(text:"Quest", scope:.pinned, order:order, source:"steam", hide32Bit:true)
            let original = catalog.results(query, pinned:members)
            let expected = original.filter { ["ready","update","broken"].contains($0) }
            XCTAssertEqual(Set(original), ["cloud","queued","update","ready","broken"])
            query.installedOnly = true
            XCTAssertEqual(catalog.results(query, pinned:members), expected)
            query.select(collection:"weekend")
            XCTAssertTrue(query.installedOnly)
            XCTAssertEqual(catalog.results(query, memberIDs:members), expected)
            XCTAssertEqual(catalog.results(query, memberIDs:members, limit:1), Array(expected.prefix(1)))
            XCTAssertTrue(catalog.results(query, memberIDs:[]).isEmpty)
            query.select(scope:.pinned)
            query.installedOnly = false
            XCTAssertEqual(catalog.results(query, pinned:members), original)
        }
    }

    func testInstalledOnlyCannotLeakIntoOtherScopes() {
        var query = DeckQuery(text:"Quest", scope:.pinned, order:.hours)
        query.installedOnly = true
        XCTAssertTrue(query.hasFilters)
        query.clearFilters()
        XCTAssertEqual(query, DeckQuery(text:"Quest", scope:.pinned, order:.hours))
        for scope in DeckScope.allCases where scope != .pinned {
            query.select(collection:"weekend")
            query.installedOnly = true
            query.select(scope:scope)
            XCTAssertFalse(query.canFilterInstalled)
            query.installedOnly = true // A stale menu action must not re-enable the filter.
            XCTAssertFalse(query.hasFilters)
            query.select(scope:.pinned)
            XCTAssertFalse(query.installedOnly)
        }
        query.installedOnly = true
        query.show(.pinned)
        XCTAssertEqual(query, DeckQuery(scope:.pinned, order:.hours))
    }

    func testPortableFolders() throws {
        var c = DeckCollections()
        let folder = try XCTUnwrap(c.create(" \n 单机  RPG   ", adding: "4"))
        XCTAssertEqual(c.folders.first?.name, "单机 RPG")
        XCTAssertFalse(c.allows(" 单机 rpg "))
        XCTAssertFalse(c.allows("  \n "))
        XCTAssertFalse(c.allows(String(repeating: "游", count: 37)))
        c.toggle("4")
        c.toggle("2", in: folder)
        XCTAssertEqual(c.favorites, ["4"])
        XCTAssertEqual(c.members(folder), ["2", "4"])
        c.rename(folder, to: "长篇")
        XCTAssertEqual(c.folders.first?.name, "长篇")
        c.toggle("4", in: folder)
        XCTAssertEqual(c.members(folder), ["2"])
        let saved = try JSONEncoder().encode(c)
        let copy = try JSONDecoder().decode(DeckCollections.self, from: saved)
        XCTAssertEqual(copy, c)
        c.remove(folder)
        XCTAssertEqual(c.favorites, ["4"])
        XCTAssertEqual(c.members(folder), [])
        c.toggle("2", in: folder)
        XCTAssertEqual(c.favorites, ["4"])
        XCTAssertNil(c.members(nil))
    }
    func testMovesAndRemoval() {
        var i = DeckTransferIndex()
        i.rebuild([nil, 24, 34, nil, 888, 24] as [Int?]) { $0 }
        XCTAssertEqual(i[24],1)
        XCTAssertEqual(i[888],4)
        XCTAssertNil(i[0])
        i.rebuild([11,24,888]) { $0 }
        XCTAssertEqual(i[888],2)
        XCTAssertNil(i[34])
        i.rebuild([] as [Int]) { $0 }
        XCTAssertNil(i[24])
    }
}
