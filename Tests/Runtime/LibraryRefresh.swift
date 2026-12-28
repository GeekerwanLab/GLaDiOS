// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Observation

// Tools/Build/check.sh supplies the same restored game model as LibraryGrid.
@MainActor enum LibraryRefresh {
    static func check() {
        let name = "org.gladios.tests.library." + UUID().uuidString
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        checkCollections()
        checkTitleSpelling(preferences)
        checkAliasSpelling(preferences)
        let hub = DeckHub(preferences: preferences)
        var game = BCDGame(id: "steam.42", title: "Old", searchAliases: ["First"], store: .steam, state: .notInstalled)
        let other = BCDGame(id: "steam.7", title: "Beta", store: .steam, state: .ready)
        func load(_ conflicts: [String] = []) { hub.load([game, other], differences: conflicts) }
        load()
        let card = hub.item(game.id)!
        let initial = hub.catalogRevision
        load()
        precondition(hub.catalogRevision == initial && hub.item(game.id) === card)

        // BCDStore applies progress before requesting a classification change.
        hub.query = DeckQuery(scope: .downloading)
        game.state = .downloading(progress: 0.1)
        hub.progress(game)
        game.state = .downloading(progress: 0.2)
        hub.progress(game)
        precondition(card.game == game && hub.results.isEmpty)
        load()
        precondition(hub.results.first === card && hub.catalogRevision == initial + 1)
        game.state = .installing(progress: 0.9)
        game.recommended = true
        hub.progress(game)
        load()
        precondition(card.game == game && hub.catalogRevision == initial + 1)
        game.state = .ready
        hub.progress(game)
        load()
        precondition(hub.installed == 2 && hub.results.isEmpty && hub.ready.contains { $0 === card })
        game.coverArt = [URL(string: "https://example.invalid/cover")!]
        load()
        precondition(card.game == game && hub.catalogRevision == initial + 2)

        hub.query = DeckQuery(text: "Old")
        game.title = "New"
        load()
        precondition(hub.results.isEmpty && card.game.title == "New")
        hub.query = DeckQuery(text: "First")
        precondition(hub.results.first === card)
        game.searchAliases = ["Second"]
        hub.progress(game)
        load()
        precondition(hub.results.isEmpty)
        hub.query = DeckQuery(text: "Second 42")
        precondition(hub.results.first === card)
        game.store = .local
        hub.progress(game)
        precondition(card.game.store == .steam)
        load()
        precondition(hub.item(game.id) === card && card.game == game)
        precondition(hub.results.isEmpty && hub.indexOfSteam(42) == nil && hub.sources == [.local, .steam])
        game.store = .steam
        load()
        precondition(hub.results.first === card && hub.indexOfSteam(42) == 0)

        hub.query = DeckQuery(scope: .nativeMac, hide32Bit: true)
        game.hasMacVersion = true
        load()
        precondition(hub.results.first === card)
        game.thirtyTwoBit = true
        load()
        precondition(hub.results.isEmpty)
        game.lastPlayed = Date(timeIntervalSince1970: 10)
        game.minutesPlayed = 5
        game.size = 123
        game.added = 1
        load()
        precondition(hub.recent.first === card)
        for order in [DeckOrder.hours, .size, .added] {
            hub.query = DeckQuery(order: order)
            precondition(hub.results.first === card)
        }
        hub.query = DeckQuery(scope: .needsAttention)
        load([game.id, game.id, "unknown"])
        precondition(hub.results.first === card && hub.needsAttention == 1)
        let revision = hub.catalogRevision
        load([game.id])
        precondition(hub.catalogRevision == revision && hub.conflicts == [game.id])
        load()
        precondition(hub.results.isEmpty && hub.needsAttention == 0)

        // Cards use the first nonempty ID. Transfers use the first Steam
        // occurrence in the original array, even when that card is local.
        var local = game
        local.store = .local
        let empty = BCDGame(id: "", title: "", store: .steam, state: .ready)
        hub.load([empty, local, game, game, other], differences: [])
        precondition(hub.total == 2 && hub.item("") == nil && card.game == local)
        precondition(hub.indexOfSteam(42) == 2 && hub.indexOfSteam(7) == 4)

        // The transfer offset belongs to a different store than the visible card.
        var tick = game
        tick.state = .downloading(progress: 0.5)
        hub.progress(tick)
        precondition(card.game == local && hub.indexOfSteam(42) == 2)
        tick.store = .epic
        hub.progress(tick)
        precondition(card.game == local)
        tick.store = .local
        tick.id = "missing"
        hub.progress(tick)
        precondition(card.game == local && hub.item(tick.id) == nil)
        tick.id = local.id
        hub.progress(tick)
        precondition(card.game == tick && hub.item(other.id)?.game == other)

        hub.load([local, other], differences: [])
        precondition(hub.indexOfSteam(42) == nil && hub.indexOfSteam(7) == 1)
        hub.load([other, game], differences: [])
        precondition(hub.item(game.id) === card && hub.indexOfSteam(42) == 1 && hub.indexOfSteam(7) == 0)
        hub.progress(local)
        precondition(card.game == game)
        hub.load([other, other], differences: [])
        precondition(hub.item(game.id) == nil && hub.indexOfSteam(42) == nil && hub.total == 1)

        hub.changeCollections { $0.toggle(other.id) }
        hub.query = DeckQuery(scope: .pinned)
        weak var previous: DeckItem?
        previous = hub.item(other.id)
        precondition(hub.results.first === previous && previous != nil)
        hub.session(true, games: [], differences: [])
        hub.progress(game)
        load([game.id])
        precondition(previous == nil && hub.results.isEmpty && hub.conflicts.isEmpty && hub.indexOfSteam(7) == nil)
        hub.session(false, games: [game, other], differences: [other.id])
        let restored = hub.item(game.id)!
        precondition(restored !== card && restored.game == game && hub.results.first?.id == other.id)
        precondition(hub.needsAttention == 1 && hub.indexOfSteam(7) == 1)
        hub.load([], differences: [])
        precondition(hub.total == 0 && hub.favorites.isEmpty && hub.item(other.id) == nil && hub.indexOfSteam(7) == nil)
    }

    // Simulate a rejected preference write without touching the app’s defaults.
    private final class Preferences: UserDefaults {
        var reject = false
        var writes = 0
        override func set(_ value: Any?, forKey key: String) {
            writes += 1
            if !reject { super.set(value, forKey: key) }
        }
    }

    private static func checkCollections() {
        let suite = "org.gladios.tests.collections." + UUID().uuidString
        let preferences = Preferences(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let key = "ideck.collections.v1"
        let game = BCDGame(id: "steam.1", title: "One", store: .steam, state: .ready)
        let other = BCDGame(id: "local.2", title: "Two", store: .local, state: .ready)
        func open() -> DeckHub {
            let hub = DeckHub(preferences: preferences)
            hub.load([game, other], differences: [])
            hub.query = DeckQuery(scope: .pinned)
            return hub
        }

        // A broken folder must not silently erase otherwise intact favorites.
        let broken = Data(#"{"favorites":["steam.1"],"folders":[{"name":"Missing ID","games":[]}]}"#.utf8)
        let duplicate = Data(#"{"favorites":[],"folders":[{"id":"a","name":"A","games":[]},{"id":"a","name":"B","games":[]}]}"#.utf8)
        for value in [broken, duplicate, Data()] {
            preferences.set(value, forKey: key)
            let hub = open()
            let count = preferences.writes
            hub.changeCollections(from: .details) { $0.toggle(other.id) }
            precondition(hub.collectionFailure?.editor == .details && hub.collectionFailure?.reason == .unreadable)
            hub.changeCollections(from: .organize) { $0.create("待玩") }
            precondition(hub.collectionFailure?.editor == .organize && hub.collectionFailure?.reason == .unreadable)
            precondition(preferences.data(forKey: key) == value && preferences.writes == count)
            precondition(hub.collections == DeckCollections() && hub.results.isEmpty)
        }
        preferences.set("unreadable", forKey: key)
        let second = open()
        second.changeCollections { $0.toggle(other.id) }
        precondition(second.collectionFailure?.reason == .unreadable && preferences.string(forKey: key) == "unreadable")
        preferences.removeObject(forKey: key)
        let first = open()
        first.changeCollections { $0.create("待玩", adding: game.id); $0.toggle(game.id) }
        let folder = first.collections.folders[0]
        let original = preferences.data(forKey: key)
        let count = preferences.writes
        second.changeCollections { $0.toggle(other.id) }
        precondition(second.collectionFailure?.reason == .changed && second.results.map(\.id) == [game.id])
        precondition(second.collections == first.collections && preferences.writes == count)
        second.changeCollections { $0.toggle(other.id) }
        precondition(second.collectionFailure == nil && open().collections.favorites == [game.id, other.id])

        first.query.select(collection: folder.id)
        second.changeCollections { $0.toggle(other.id, in: folder.id) }
        first.changeCollections(expecting: folder) { $0.remove(folder.id) }
        precondition(first.collectionFailure?.reason == .changed && first.results.count == 2)
        first.changeCollections(expecting: folder) { $0.remove(folder.id) }
        precondition(first.collectionFailure?.reason == .changed && open().collections == second.collections)
        let current = first.collections.folders[0]
        preferences.reject = true
        first.changeCollections(expecting: current) { $0.remove(folder.id) }
        precondition(first.collectionFailure?.reason == .unconfirmed && first.query.collection == folder.id)
        precondition(first.collections == open().collections && first.results.count == 2)
        preferences.reject = false
        first.changeCollections(expecting: current) { $0.remove(folder.id) }
        precondition(first.collectionFailure == nil && first.query.collection == nil && open().collections.folders.isEmpty)
        precondition(open().collections.favorites == [game.id, other.id])

        preferences.set(original, forKey: key)
        let restored = open()
        preferences.set(broken, forKey: key)
        restored.changeCollections { $0.toggle(game.id) }
        precondition(restored.collectionFailure?.reason == .unreadable && restored.favorites.first?.id == game.id)
        preferences.set(original, forKey: key)
        restored.changeCollections { $0.toggle(game.id) }
        precondition(restored.collectionFailure == nil && restored.results.isEmpty && open().collections.folders == [folder])
    }

    private static func checkTitleSpelling(_ preferences: UserDefaults) {
        let hub = DeckHub(preferences: preferences)
        hub.query = DeckQuery(order: .title)
        var a = BCDGame(id: "steam.2", title: "Caf\u{e9}", store: .steam, state: .ready)
        var b = BCDGame(id: "steam.1", title: a.title, store: .steam, state: .notInstalled)
        hub.load([a, b], differences: [])
        let card = hub.item(a.id)!
        var notified = false
        withObservationTracking { _ = card.game.title } onChange: {
            MainActor.assumeIsolated { notified = true }
        }

        // Only the other game changes under BCDGame equality.
        a.title = "Cafe\u{301}"
        b.searchAliases = ["peer"]
        hub.load([a, b], differences: [])
        precondition(notified && hub.item(a.id) === card && card.game.title.utf8.elementsEqual(a.title.utf8))
        let refreshed = hub.results.map(\.id)
        hub.query.text = "peer"
        precondition(hub.results.map(\.id) == [b.id])
        hub.query.text = ""

        // Compare against a fresh sort without assuming a particular locale.
        hub.session(true, games: [], differences: [])
        hub.session(false, games: [a, b], differences: [])
        precondition(hub.results.map(\.id) == refreshed)
        a.title = b.title
        hub.load([a, b], differences: [])
        precondition(hub.item(a.id)!.game.title.utf8.elementsEqual(a.title.utf8))
    }

    private static func checkAliasSpelling(_ preferences: UserDefaults) {
        let hub = DeckHub(preferences: preferences)
        let rebuilt = DeckHub(preferences: preferences)
        let decomposed = "\u{1100}\u{1161}"
        var a = BCDGame(id: "steam.1", title: "Anchor", searchAliases: ["First", "\u{ac00}"],
                        store: .steam, state: .ready)
        var b = BCDGame(id: "steam.2", title: "Beta", store: .steam, state: .ready)
        for library in [hub, rebuilt] {
            library.query = DeckQuery(text: decomposed)
            library.load([a, b], differences: [])
        }
        let card = hub.item(a.id)!
        a.searchAliases[1] = decomposed
        b.minutesPlayed = 42
        hub.load([a, b], differences: [])
        precondition(hub.item(a.id) === card && card.game.searchAliases[1].utf8.elementsEqual(decomposed.utf8))

        // The duplicate forces a full row rebuild with the same two unique games.
        rebuilt.load([a, b, b], differences: [])
        precondition(hub.results.map(\.id) == rebuilt.results.map(\.id))
    }
}
