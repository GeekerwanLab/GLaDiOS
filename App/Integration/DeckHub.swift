import Foundation
import Observation

/// The store publishes a snapshot on a catalog change. A download has its own
/// progress lane and never needs to sort the library again during a file transfer.
@MainActor @Observable final class DeckItem: Identifiable {
    nonisolated let id: String
    @ObservationIgnored private var storedGame: BCDGame
    var game: BCDGame {
        access(keyPath: \.game)
        return storedGame
    }
    // progress() can update the card before load() publishes its catalog row.
    @ObservationIgnored fileprivate var needsRecord = true
    init(_ game: BCDGame) {
        self.id = game.id
        storedGame = game
    }
    // Only a catalog load may change the store owning this ID.
    fileprivate func applyProgress(_ next: BCDGame) {
        guard next.store == storedGame.store else { return }
        apply(next)
    }
    func apply(_ next: BCDGame) {
        guard next != storedGame || next.isWindowsDesktop != storedGame.isWindowsDesktop ||
                !DeckCatalog.sameSpelling(next.title, storedGame.title) ||
                !DeckCatalog.sameAliases(next.searchAliases, storedGame.searchAliases) else { return }
        needsRecord = true
        // Observation's default setter skips notifications for equal BCDGame values.
        withMutation(keyPath: \.game) { storedGame = next }
    }
}

/// The library view owns this snapshot. Column changes only affect how
/// indices are traversed, never the scroll targets or their order.
final class DeckLibraryGrid: Equatable {
    struct Tile: Identifiable {
        let id: String
        let item: DeckItem
    }
    let tiles: [Tile]
    let offsets: [String: Int]

    init(_ items: [DeckItem]) {
        var offsets: [String: Int] = [:]
        offsets.reserveCapacity(items.count)
        tiles = items.enumerated().map { index, item in
            let key = "library.game." + item.id
            offsets[key] = index
            return Tile(id: key, item: item)
        }
        self.offsets = offsets
    }

    static func == (lhs: DeckLibraryGrid, rhs: DeckLibraryGrid) -> Bool { lhs === rhs }
}

extension BCDGame {
    var catalogAvailability: DeckRecord.Availability {
        switch state {
        case .ready: .ready
        case .queued, .downloading, .installing: .queued
        case .notInstalled: .cloud
        case .updateAvailable: .update
        case .broken: .damaged
        }
    }
    var deckSteamID: Int? { store == .steam ? DeckTransferIndex.steamID(id) : nil }
    var deckSource: String { isWindowsDesktop ? "Windows" : (store == .local ? deckText("本地", "Local") : store.title) }
    func record(steamID: Int?, conflict: Bool) -> DeckRecord {
        var aliases = searchAliases
        if let appID = steamID.map(String.init), !aliases.contains(appID) { aliases.append(appID) }
        return DeckRecord(id: id, title: title, aliases: aliases, source: store.rawValue,
                          availability: catalogAvailability, played: lastPlayed, minutes: minutesPlayed,
                          added: added, bytes: size, is32Bit: thirtyTwoBit, hasMacVersion: hasMacVersion,
                          conflict: conflict, isWindowsDesktop: isWindowsDesktop)
    }
}

@MainActor @Observable final class DeckHub {
    @ObservationIgnored private var index = DeckCatalog()
    @ObservationIgnored private var byID: [String: DeckItem] = [:]
    @ObservationIgnored private var steamIndex = DeckTransferIndex()
    @ObservationIgnored private let preferences: UserDefaults
    private static let collectionKey = "ideck.collections.v1"
    enum CollectionEditor { case library, details, organize }
    enum CollectionFailure { case unreadable, changed, unconfirmed }
    var collectionFailure: (editor: CollectionEditor, reason: CollectionFailure)?
    private(set) var collections: DeckCollections
    private(set) var paused = false
    private(set) var conflicts: Set<String> = []
    private(set) var catalogRevision: UInt64 = 0
    private(set) var total = 0
    private(set) var needsAttention = 0
    private(set) var installed = 0
    private(set) var sources: [BCDStoreFront] = []
    private(set) var carousel: [DeckItem] = []
    private(set) var recent: [DeckItem] = []
    private(set) var ready: [DeckItem] = []
    private(set) var favorites: [DeckItem] = []
    private(set) var results: [DeckItem] = [] { didSet { cachedGrid = nil } }
    @ObservationIgnored private weak var cachedGrid: DeckLibraryGrid?
    var libraryGrid: DeckLibraryGrid {
        let items = results // Track results even when reusing the grid.
        if let cachedGrid { return cachedGrid }
        let grid = DeckLibraryGrid(items)
        cachedGrid = grid
        return grid
    }
    var query = DeckQuery() { didSet { if !paused && query != oldValue { filter() } } }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        collections = Self.readCollections(preferences) ?? DeckCollections()
    }

    // Only an absent preference means no favorites or folders. The empty
    // display fallback for unreadable data must never overwrite that data.
    private static func readCollections(_ preferences: UserDefaults) -> DeckCollections? {
        guard let object = preferences.object(forKey: collectionKey) else { return DeckCollections() }
        guard let data = object as? Data,
              let value = try? JSONDecoder().decode(DeckCollections.self, from: data) else { return nil }
        var ids = Set<String>()
        guard value.folders.allSatisfy({ !$0.id.isEmpty && ids.insert($0.id).inserted }) else { return nil }
        return value
    }

    func item(_ id: String?) -> DeckItem? {
        guard let id else { return nil }
        return byID[id]
    }

    var showsSteamNotices: Bool { query.text.isEmpty && (query.source == nil || query.source == "steam") }
    var conflictNotices: ArraySlice<String> { conflicts.sorted().prefix(3) }

    func isLibraryResult(_ item: DeckItem, key: String) -> Bool {
        if let grid = cachedGrid { return grid.offsets[key] != nil }
        // A filter can change before SwiftUI creates the next grid. Check the
        // existing results directly without building a grid for one press.
        return results.contains { $0 === item }
    }

    func indexOfSteam(_ id: Int) -> Int? { steamIndex[id] }

    func progress(_ game: BCDGame) {
        guard !paused else { return }
        byID[game.id]?.applyProgress(game)
    }

    func session(_ running: Bool, games: [BCDGame], differences: [String]) {
        guard running != paused else { return }
        paused = running
        if running {
            // Nothing is rendering the catalog. Drop derived tables, card
            // references and cached query strings, keeping just navigation.
            index = DeckCatalog()
            steamIndex = DeckTransferIndex()
            byID = [:]
            carousel = []
            recent = []
            ready = []
            favorites = []
            if !results.isEmpty { results = [] }
            conflicts = []
        } else {
            load(games, differences: differences)
        }
    }

    // An empty or duplicate ID in the previous input can shift every transfer
    // offset, even when the new input matches the deduplicated catalog.
    private func refresh(_ games: [BCDGame], conflicts: Set<String>) -> [DeckRecord]? {
        var rows = index.records
        guard games.count == steamIndex.count, games.count == rows.count,
              games.indices.allSatisfy({ i in
                  rows[i].id == games[i].id && rows[i].source == games[i].store.rawValue
              }) else { return nil }
        for (i, game) in games.enumerated() {
            guard let card = byID[game.id] else { return nil }
            card.apply(game)
            let conflict = conflicts.contains(game.id)
            if card.needsRecord || rows[i].conflict != conflict {
                let row = game.record(steamID: game.deckSteamID, conflict: conflict)
                if rows[i] != row || !DeckCatalog.sameSpelling(rows[i].title, row.title) ||
                    !DeckCatalog.sameAliases(rows[i].aliases, row.aliases) {
                    rows[i] = row
                }
                card.needsRecord = false
            }
        }
        return rows
    }

    private func rebuild(_ games: [BCDGame], conflicts: Set<String>) -> [DeckRecord] {
        let steamIDs = games.map(\.deckSteamID)
        var cards: [String: DeckItem] = [:]
        var rows: [DeckRecord] = []
        cards.reserveCapacity(games.count)
        rows.reserveCapacity(games.count)
        for (i, game) in games.enumerated() where !game.id.isEmpty && cards[game.id] == nil {
            let card = byID[game.id] ?? DeckItem(game)
            card.apply(game)
            card.needsRecord = false
            cards[game.id] = card
            rows.append(game.record(steamID: steamIDs[i], conflict: conflicts.contains(game.id)))
        }
        byID = cards
        steamIndex.rebuild(steamIDs) { $0 }
        return rows
    }

    func load(_ games: [BCDGame], differences: [String]) {
        guard !paused else { return }
        let pending = Set(differences)
        if conflicts != pending { conflicts = pending }
        let rows = refresh(games, conflicts: pending) ?? rebuild(games, conflicts: pending)
        guard index.update(rows) || total != rows.count || rows.isEmpty else { return }
        catalogRevision &+= 1
        total = rows.count
        installed = index.installed
        needsAttention = index.needsAttention
        sources = index.sources.compactMap(BCDStoreFront.init(rawValue:))
        recent = items(.init(scope: .recentlyPlayed), limit: 18)
        ready = items(.init(scope: .installed), limit: 18)
        var seen: Set<String> = []
        let candidates = (ready + recent + items(DeckQuery(), limit: 24))
        carousel = Array(candidates.filter { !$0.game.isWindowsDesktop && seen.insert($0.id).inserted }.prefix(16))
        if carousel.isEmpty { carousel = Array(ready.prefix(1)) }
        refreshFavorites()
        filter()
    }

    private func resultIDs(_ q: DeckQuery, limit: Int? = nil) -> [String] {
        index.results(q, pinned: collections.favorites, memberIDs: collections.members(q.collection),
                      limit: limit)
    }
    private func items(_ q: DeckQuery, limit: Int) -> [DeckItem] {
        resultIDs(q, limit: limit).compactMap { byID[$0] }
    }
    private func filter() {
        let ids = resultIDs(query)
        // Cards update in place. Only a different ordered ID sequence needs a new grid.
        guard ids.count != results.count || !results.elementsEqual(ids, by: { $0.id == $1 }) else { return }
        results = ids.compactMap { byID[$0] }
    }
    private func refreshFavorites() { favorites = items(.init(scope: .pinned), limit: 18) }

    func changeCollections(from editor: CollectionEditor = .library, expecting folder: DeckCollections.Folder? = nil,
                           _ change: (inout DeckCollections) -> Void) {
        guard let current = Self.readCollections(preferences) else {
            collectionFailure = (editor, .unreadable)
            return
        }
        // Replaying a toggle or confirmed removal against a newer record can
        // reverse another edit. Refresh first and let the player review it.
        guard current == collections, folder.map(current.folders.contains) ?? true else {
            if current != collections { publishCollections(current) }
            collectionFailure = (editor, .changed)
            return
        }
        collectionFailure = nil
        var next = current
        change(&next)
        guard next != current else { return }
        if let data = try? JSONEncoder().encode(next) {
            preferences.set(data, forKey: Self.collectionKey)
            if preferences.data(forKey: Self.collectionKey) == data {
                publishCollections(next)
                return
            }
        }
        collectionFailure = (editor, .unconfirmed)
    }

    private func publishCollections(_ next: DeckCollections) {
        collections = next
        if let folder = query.collection, !next.folders.contains(where: { $0.id == folder }) {
            query.collection = nil
        }
        if !paused {
            refreshFavorites()
            if query.scope == .pinned || query.collection != nil { filter() }
        }
    }
}
