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
