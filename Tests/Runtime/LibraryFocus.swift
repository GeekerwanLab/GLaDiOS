// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

import Combine
import Foundation

// Only the controller hardware and unrelated shell state are absent.
enum BCDDuoFeatures { static let active = false }
enum BCDFocusSteppers { static func step(_ id: String?, _ direction: BCDMove) -> Bool { false } }
enum BCDTab: String { case home, library, store, downloads }
@MainActor final class DeckNavigation {
    static let tabs: [BCDTab] = [.home, .library, .store, .downloads]
    var settings = false
    var tab = BCDTab.library
    var tabsBelowContent = false
    var returnFromHeader: String?
    var spotlight: String?
    var opened: BCDGame?
}
struct BCDStore {
    struct Download { let id: String }
    let downloads = [Download]()
    let deck: DeckHub
}

@main @MainActor final class LibraryFocus {
    let focus = BCDFocus(), nav = DeckNavigation(), gridOwner = UUID()
    let hub: DeckHub
    var grid: DeckLibraryGrid
    var columns = 6

    init(_ defaults: UserDefaults) {
        hub = DeckHub(preferences: defaults)
        let games = (0..<30).map { i in
            let title = deckText("游戏", "Game") + " \(i)"
            return BCDGame(id: "steam.\(i)", title: title, store: .steam, state: .ready)
        }
        hub.load(games, differences: [])
        grid = hub.libraryGrid
        focus.scope(to: "library.")
        focus.preview(focused: grid.tiles[0].id)
        focus.deckRoute = { [weak focus, weak nav, weak hub] id, direction in
            guard let focus, let nav, let hub else { return false }
            return DeckShellRoute.move(direction, from: id, focus: focus, nav: nav, store: BCDStore(deck: hub))
        }
        let chip = hub.query.scopeKey, owner = UUID()
        focus.register(chip, frame: CGRect(x: 0, y: 0, width: 80, height: 44), owner: owner)
        focus.setAction(chip, {}, owner: owner)
        setGrid(grid)
    }

    func mount(_ owner: UUID) {
        let tile = grid.tiles[6]
        focus.register(tile.id, frame: CGRect(x: 0, y: -115.5, width: 100, height: 155), owner: owner)
        focus.setAction(tile.id, gameAction(tile.item.id, tile: tile.id), owner: owner)
        precondition(focus.hasControl(tile.id))
    }

    func replay() -> Bool {
        // Two 80 ms runs with and without a warning had this same event order.
        let id = grid.tiles[6].id, first = grid.tiles[0].id, owner = UUID()
        mount(owner)
        for _ in 0..<4 { focus.move(.down) }
        for _ in 0..<4 { focus.move(.up) }
        precondition(focus.focused == first)
        for _ in 0..<3 { focus.move(.down) }
        focus.move(.up)
        precondition(focus.focused == grid.tiles[12].id)
        focus.move(.up)
        precondition(focus.focused == id && focus.frame(of: id)?.minY == -115.5)
        focus.unregister(id, owner: owner)
        let saved = focus.focused
        precondition(!focus.hasControl(id) && focus.frame(of: id) == nil)
        focus.move(.up)
        print("\(DeckLanguage.current.rawValue) remove=\(saved ?? "nil") next=\(focus.focused ?? "nil")")
        guard saved == id, focus.focused == first else { return false }
        mount(owner)
        precondition(focus.focused == first)
        focus.move(.up)
        precondition(focus.focused == hub.query.scopeKey)
        return true
    }

    func checkCleanup() {
        let id = grid.tiles[6].id, old = UUID(), owner = UUID()
        focus.preview(focused: id)
        mount(old)
        mount(owner)
        focus.unregister(id, owner: old)
        focus.press(.a)
        precondition(focus.hasControl(id) && nav.opened?.id == grid.tiles[6].item.id)
        focus.unregister(id, owner: owner)
        nav.opened = nil
        focus.press(.a)
        precondition(nav.opened == nil)
        focus.removeNavigator("library.game.", owner: UUID())
        precondition(focus.focused == id)
        // A one-column layout must navigate from the same logical tile.
        columns = 1
        setGrid(grid)
        focus.move(.up)
        precondition(focus.focused == grid.tiles[5].id)
        focus.move(.down)
        precondition(focus.focused == id)
        focus.touched()
        precondition(focus.focused == nil)
        focus.preview(focused: id)
        mount(owner)
        focus.touched()
        focus.unregister(id, owner: owner)
        precondition(focus.focused == nil)
        focus.preview(focused: "library.game.missing")
        focus.unregister("library.game.missing", owner: old)
        precondition(focus.focused == nil)
        for end in ["tab", "disabled", "unmount", "paused"] {
            focus.scope(to: "library.")
            setGrid(grid)
            focus.preview(focused: id)
            mount(owner)
            if end == "disabled" { focus.enabled = false }
            if end == "paused" { hub.session(true, games: [], differences: []) }
            focus.unregister(id, owner: owner)
            if end == "tab" { focus.scope(to: "home.") }
            if end == "unmount" { focus.removeNavigator("library.game.", owner: gridOwner) }
            precondition(focus.focused == nil)
            focus.enabled = true
        }
    }

    func checkRemoval(before: Bool, covered: Bool, empty: Bool, filter: Bool) {
        let id = grid.tiles[6].id, owner = UUID()
        focus.preview(focused: id)
        mount(owner)
        if covered {
            focus.openLayer("game.")
            focus.focused = "game.favorite"
        }
        if before { focus.unregister(id, owner: owner) }
        if filter {
            hub.query.text = empty ? "absent" : deckText("游戏 28", "Game 28")
        } else {
            hub.load(empty ? [] : [grid.tiles[3].item.game], differences: [])
        }
        precondition(hub.results.count == (empty ? 0 : 1))
        if !before { focus.unregister(id, owner: owner) }
        grid = hub.libraryGrid
        setGrid(grid)
        if covered {
            precondition(focus.focused == "game.favorite")
            focus.closeLayer("game.")
            restoreGridFocus(grid)
        }
        precondition(focus.focused == (grid.tiles.first?.id ?? "library.empty"))
    }

    // Menu requests dismissal before SwiftUI removes the old rows. A second
    // sample must not reopen a prompt, reset a value, or move the old ring.
    static func checkSettingsDismissal() {
        let focus = BCDFocus(), nav = DeckNavigation()
        let row = "settings.all.reset-defaults", old = UUID()
        var choices = 0, resets = 0, moves = 0, menus = 0
        focus.openLayer("settings.")
        nav.settings = true
        focus.setAction(row, { choices += 1 }, owner: old)
        focus.preview(focused: row)
        focus.steer = { _ in moves += 1; return true }
        focus.setHandlers([
            (BCDHint(button: .menu, title: ""), { [weak focus] in
                guard let focus else { return }
                menus += 1
                nav.closeSettings(focus: focus)
            }),
            (BCDHint(button: .y, title: ""), { resets += 1 })
        ])
        focus.press(.menu)
        focus.press(.a)
        focus.press(.y)
        focus.move(.up)
        focus.press(.menu)
        precondition(!nav.settings && focus.ownsLayer("settings.") && menus == 1)
        precondition(choices == 0 && resets == 0 && moves == 0)
        focus.openLayer("system.")
        focus.setHandlers([(BCDHint(button: .y, title: ""), { resets += 1 })])
        focus.press(.y)
        focus.closeLayer("system.")
        focus.press(.y)
        precondition(resets == 1)
        focus.closeLayer("settings.")
        nav.settings = true
        focus.openLayer("settings.")
        focus.setAction(row, { choices += 1 }, owner: UUID())
        focus.unregister(row, owner: old)
        focus.preview(focused: row)
        focus.press(.a)
        precondition(choices == 1)
    }

    static func checkControllerHandoff() {
        let focus = BCDFocus(), owner = UUID()
        let row = "library.game.1"
        var moves = 0, actions = 0, transitions: [Bool] = []
        focus.scope(to: "library.")
        focus.setAction(row, { actions += 1 }, owner: owner)
        focus.register(row, frame: CGRect(x: 0, y: 0, width: 44, height: 44), owner: owner)
        focus.preview(focused: row)
        focus.touched()
        focus.deckRoute = { id, _ in
            precondition(id == row)
            moves += 1
            return true
        }
        let observer = focus.$controllerActive.dropFirst().sink { transitions.append($0) }
        defer { observer.cancel() }
        focus.move(.left)
        precondition(focus.controllerActive && focus.focused == row && moves == 0)
        for _ in 0..<8 {
            focus.move(.left)
            focus.press(.a)
        }
        precondition(moves == 8 && actions == 8 && transitions == [true])
        focus.touched()
        focus.touched()
        focus.enabled = false
        focus.press(.a)
        focus.move(.right)
        precondition(!focus.controllerActive && actions == 8 && moves == 8)
        focus.enabled = true
        focus.press(.a)
        focus.press(.a)
        precondition(actions == 10 && transitions == [true, false, true])
    }

    static func main() {
        checkControllerHandoff()
        checkSettingsDismissal()
        let suite = "test.library.focus." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        guard LibraryFocus(defaults).replay() else { exit(1) }
        LibraryFocus(defaults).checkCleanup()
        // Navigators without a recycling policy still clear selection on unregister.
        let focus = BCDFocus()
        focus.setNavigator("game.", owner: UUID()) { _ in false }
        focus.openLayer("game.")
        focus.preview(focused: "game.favorite")
        focus.unregister("game.favorite")
        precondition(focus.focused == nil)
        focus.closeLayer("game.")
        focus.retainsRow = { $0 == "settings.row" }
        focus.preview(focused: "settings.row")
        focus.unregister("settings.row")
        precondition(focus.focused == "settings.row")
        focus.touched()
        precondition(focus.focused == nil)
        for before in [false, true] {
            for covered in [false, true] {
                for empty in [false, true] {
                    for filter in [false, true] {
                        LibraryFocus(defaults).checkRemoval(before: before, covered: covered, empty: empty, filter: filter)
                    }
                }
            }
        }
        print("Library focus checks passed")
    }
}
