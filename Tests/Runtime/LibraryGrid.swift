// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import Foundation
import Observation

// Tools/Build/check.sh supplies the restored game model and the actual navigator.

enum BCDMove { case up, down, left, right }
@MainActor final class BCDFocus {
    var focused: String? = "library.empty"
    var layerOpen = false
    var route: ((BCDMove) -> Bool)?
    func ownsRoot(_ prefix: String) -> Bool { prefix == "library." && !layerOpen }
    func setNavigator(_ prefix: String, owner: UUID, move: @escaping (BCDMove) -> Bool) {
        precondition(prefix == "library.game.")
        route = move
    }
}
@MainActor final class DeckNavigation {
    var tabsBelowContent = false
    var returnFromHeader: String?
}
enum DeckShellRoute {
    static func aboveGames(_ focus: BCDFocus, _ query: DeckQuery) -> String { "library.scope.type." + query.scope.rawValue }
}

@main @MainActor final class GridCheck {
    let focus = BCDFocus(), nav = DeckNavigation(), gridOwner = UUID()
    let hub: DeckHub
    var columns = 3
    var grid: DeckLibraryGrid
    var notified = false

    init(_ hub: DeckHub) {
        self.hub = hub
        grid = hub.libraryGrid
    }

    func refresh(_ ids: [String]) {
        let next = hub.libraryGrid
        precondition(next != grid)
        grid = next
        setGrid(grid)
        precondition(grid.tiles.map(\.id) == ids.map { "library.game." + $0 })
        for (i, tile) in grid.tiles.enumerated() {
            precondition(grid.offsets[tile.id] == i && tile.item === hub.item(ids[i]))
        }
    }

    func move(_ direction: BCDMove, _ target: String) {
        precondition(focus.route?(direction) == true && focus.focused == target)
    }

    func check() {
        let ids = ["steam.1", "steam.2", "steam.3", "steam.4", "epic.5"]
        var games = ids.enumerated().map { i, id in
            BCDGame(id: id, title: i < 2 ? "Twin" : "Zoo \(i)", store: i == 4 ? .epic : .steam,
                    state: .ready, minutesPlayed: i)
        }
        hub.load(games + [games[0]], differences: [])
        refresh(ids)
        precondition(focus.focused == "library.game.steam.1")
        for _ in 0..<64 {
            move(.right, "library.game.steam.2")
            move(.left, "library.game.steam.1")
            precondition(hub.libraryGrid === grid)
        }
        move(.left, "library.game.steam.1")
        move(.right, "library.game.steam.2")
        move(.right, "library.game.steam.3")
        move(.right, "library.game.steam.3")
        move(.down, "library.game.epic.5")
        move(.down, "library.game.epic.5")
        nav.tabsBelowContent = true
        move(.down, "deck.header.tab.library")
        precondition(nav.returnFromHeader == "library.game.epic.5")
        focus.focused = nav.returnFromHeader
        columns = 1
        setGrid(grid)
        move(.left, "library.game.epic.5")
        move(.up, "library.game.steam.4")

        withObservationTracking { _ = hub.libraryGrid } onChange: { [weak self] in
            MainActor.assumeIsolated { self?.notified = true }
        }
        games[0].size = 42
        hub.load(games, differences: [])
        hub.query.order = .title
        precondition(!notified && grid == hub.libraryGrid && grid.tiles.first?.item.game.size == 42)
        hub.query.order = .hours
        precondition(notified)
        refresh(Array(ids.reversed()))
        precondition(focus.focused == "library.game.steam.4")
        move(.up, "library.game.epic.5")
        move(.up, "library.scope.type.all")
        hub.query.source = "steam"
        refresh(Array(ids.prefix(4).reversed()))
        precondition(focus.focused == "library.scope.type.all")
        focus.focused = "library.game.steam.4"
        hub.query.text = "twin"
        refresh(["steam.2", "steam.1"])
        precondition(focus.focused == "library.game.steam.2")
        hub.query.text = "absent"
        refresh([])
        precondition(focus.focused == "library.empty")

        hub.changeCollections { $0.toggle("steam.1"); $0.toggle("steam.2") }
        hub.query = DeckQuery(scope: .pinned)
        refresh(["steam.1", "steam.2"])
        move(.down, "library.game.steam.2")
        let saved = focus.focused
        focus.layerOpen = true
        focus.focused = "game.favorite"
        hub.changeCollections { $0.toggle("steam.2") }
        refresh(["steam.1"])
        precondition(focus.focused == "game.favorite")
        focus.layerOpen = false
        focus.focused = saved
        restoreGridFocus(grid)
        precondition(focus.focused == "library.game.steam.1")

        weak var formerItem: DeckItem?
        formerItem = grid.tiles.first?.item
        hub.session(true, games: games, differences: [])
        refresh([])
        precondition(formerItem == nil && hub.item("steam.1") == nil)
        hub.query = DeckQuery(text: "Twin")
        precondition(grid == hub.libraryGrid)
        hub.session(false, games: games, differences: [])
        refresh(["steam.1", "steam.2"])
        precondition(focus.focused == "library.game.steam.1")
    }

    static func main() {
        LibraryRefresh.check()
        let suite = "test.library.grid." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let hub = DeckHub(preferences: preferences)
        weak var released: DeckLibraryGrid?
        let focus: BCDFocus
        do {
            let screen = GridCheck(hub)
            screen.check()
            focus = screen.focus
            released = screen.grid
        }
        precondition(released == nil && focus.route?(.down) == false)
        print("Library refresh and grid checks passed")
    }
}
