// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Keep only ordering information. Neither Steam metadata nor game artwork
/// should survive a rebuild just because the titles have not changed.
struct DeckSteamOrder {
    private var ids: [Int] = []
    private var installedCount = 0
    private var steamLocale: Locale?
    private var titles: [String] = []
    private var offsets: [Int] = []
    private var gamesLocale: Locale?

    mutating func items<Item: Identifiable>(
        _ byID: [Int: Item], previousNames: [Int: String],
        key: (Item) -> (name: String, installed: Bool), sorted: () -> [Item]
    ) -> [Item] where Item.ID == Int {
        let locale = Locale.current
        if steamLocale == locale, ids.count == byID.count {
            var result: [Item] = []
            result.reserveCapacity(ids.count)
            for (index, id) in ids.enumerated() {
                guard let item = byID[id], let old = previousNames[id] else { break }
                let current = key(item)
                guard current.installed == (index < installedCount),
                      DeckCatalog.sameSpelling(current.name, old) else { break }
                result.append(item)
            }
            if result.count == ids.count { return result }
        }
        let result = sorted()
        ids = result.map(\.id)
        installedCount = result.prefix { key($0).installed }.count
        steamLocale = locale
        return result
    }

    /// Preserve merge order for ties, including duplicate IDs. Keep the actual
    /// input titles: the store may skip publishing canonically equivalent strings
    /// even when localizedStandardCompare distinguishes their encodings.
    mutating func sort<Game>(_ games: inout [Game], title: (Game) -> String) {
        let locale = Locale.current
        var rebuild = gamesLocale != locale || titles.count != games.count
        if rebuild {
            titles = games.map(title)
            gamesLocale = locale
        } else {
            var edited: Int?
            for i in games.indices {
                let name = title(games[i])
                guard !DeckCatalog.sameSpelling(name, titles[i]) else { continue }
                titles[i] = name
                if edited != nil { rebuild = true }
                edited = i
            }
            if let edited, !rebuild { reposition(edited) }
        }
        if rebuild {
            offsets = titles.indices.sorted {
                titles[$0].localizedStandardCompare(titles[$1]) == .orderedAscending
            }
        }
        games = offsets.map { games[$0] }
    }

    /// A single rename leaves all other entries in order. Equal titles
    /// retain their incoming positions relative to one another, even across stores.
    private mutating func reposition(_ edited: Int) {
        offsets.removeAll { $0 == edited }
        var low = 0, high = offsets.count
        while low < high {
            let mid = (low + high) / 2
            let i = offsets[mid]
            let comparison = titles[i].localizedStandardCompare(titles[edited])
            if comparison == .orderedAscending || (comparison == .orderedSame && i < edited) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        offsets.insert(edited, at: low)
    }
}
