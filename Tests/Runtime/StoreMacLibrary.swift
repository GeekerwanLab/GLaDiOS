// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Exercise the restored store parsers with offline catalog and legacy cache data.
@main enum StoreMacLibrary {
    static func main() throws {
        let gog = try BCDGOGCatalog.parsePage(["products": [
            ["id":"1", "title":"Both", "worksOn":["Windows":true, "Mac":true]],
            ["id":"2", "title":"Windows", "worksOn":["Windows":true, "Mac":false]],
            ["id":"3", "title":"Unknown", "worksOn":["Windows":true]],
            ["id":"4", "title":"Mac only", "worksOn":["Mac":true]]
        ]]).products
        precondition(gog.map(\.id) == ["1", "2", "3"])
        precondition(gog.map(\.hasMacVersion) == [true, false, false])

        let epic = BCDEpicCatalog.parseBulk([
            "both": ["title":"Both", "releaseInfo":[["platform":["Windows","Mac"]]]],
            "split": ["title":"Split", "releaseInfo":[["platform":"Windows"], ["platform":"macOS"]]],
            "windows": ["title":"Mac", "releaseInfo":[["platform":"Windows"]]],
            "unknown": ["title":"Unknown"],
            "mac": ["title":"Mac only", "releaseInfo":[["platform":"Mac"]]]
        ])
        precondition(epic["both"]?.kind == .game && epic["both"]?.hasMacVersion == true)
        precondition(epic["split"]?.hasMacVersion == true)
        precondition(epic["windows"]?.hasMacVersion == false && epic["unknown"]?.hasMacVersion == false)
        precondition(epic["mac"]?.kind == .notWindows)

        let oldGOG = try JSONDecoder().decode(BCDGOGProduct.self, from: Data(#"{"id":"1","title":"Both"}"#.utf8))
        let oldEpic = try JSONDecoder().decode(BCDEpicItem.self, from: Data(
            #"{"id":"A","namespace":"n","catalogItemId":"both","kind":"game","revision":2}"#.utf8))
        precondition(oldGOG.hasMacVersion == nil && oldEpic.hasMacVersion == nil)
        precondition(oldEpic.revision != BCDEpicCatalog.revision)
        print("Mac library: GOG and Epic platform metadata and legacy caches passed")
    }
}
