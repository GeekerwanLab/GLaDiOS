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

    func testNativeMacIncludesOwnedGamesAcrossInstallStates() {
        let scopes = DeckScope.allCases
        XCTAssertEqual(scopes.drop(while: { $0 != .pinned }).dropFirst().first, .nativeMac)
        XCTAssertEqual(DeckScope.nativeMac.title, "原生Mac游戏")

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

    func testMacOfferRefreshReusesSearchIndex() {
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
        XCTAssertEqual(catalog.indexBuilds, 1)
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
