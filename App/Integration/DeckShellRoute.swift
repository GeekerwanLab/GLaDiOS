// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension DeckQuery {
    var scopeKey:String {
        if let collection { return "library.scope.folder."+collection }
        return "library.scope.type."+scope.rawValue
    }
}

/// Backend IDs must not double as another row's Stop control or as page controls.
/// Keep existing focus IDs for normal jobs. The escaped namespace always ends
/// in .main and escapes its own prefix, so it is independent of queue order.
enum DeckTransferFocus {
    static let shortcut = "downloads.attention"
    static let filter = "downloads.filter"
    static let clear = "downloads.clear"
    static let library = "downloads.library"
    static let storage = "downloads.storage"
    static let cancel = ".cancel"

    static func row(_ id: String) -> String {
        let key = "downloads." + id
        if id.hasSuffix(cancel) || id.hasPrefix("row.") || id.hasPrefix("duplicate.") ||
            key == shortcut || key == library || key == storage || key == filter || key == clear {
            return "downloads.row." + id + ".main"
        }
        return key
    }

    static func primary(_ control: String) -> String {
        control.hasSuffix(cancel) ? String(control.dropLast(cancel.count)) : control
    }
}

/// Explicit boundaries join the toolbar, tabs and lazy content. Horizontal
/// movement inside a rail and movement within a grid belong to those views.
@MainActor enum DeckShellRoute {
    private static let libraryTools = ["library.view","library.filter","library.tools",
                                       "library.search","library.clear","library.cancel"]
    private static func notices(_ focus:BCDFocus) -> [String] {
        ["library.source","library.signin"].filter(focus.hasControl) + focus.visibleControls("library.conflict.")
    }
    private static func scope(_ focus:BCDFocus,_ query:DeckQuery) -> String? {
        if focus.hasControl(query.scopeKey) { return query.scopeKey }
        return focus.visibleControls("library.scope.").first
    }
    static func aboveGames(_ focus:BCDFocus,_ query:DeckQuery) -> String {
        notices(focus).last ?? scope(focus,query) ?? libraryTools.first(where:focus.hasControl) ?? "deck.header.search"
    }

    static func move(_ direction:BCDMove,from id:String?,focus:BCDFocus,
                     nav:DeckNavigation,store:BCDStore) -> Bool {
        let hub=store.deck
        let bar="deck.header."
        let here=bar+"tab."+nav.tab.rawValue
        func go(_ next:String?) -> Bool {
            guard let next else { return false }
            focus.focused=next
            return true
        }
        func first(_ prefix:String)->String? {focus.visibleControls(prefix).first}
        func games() -> String? {
            first("library.empty") ?? hub.results.first.map { "library.game."+$0.id }
        }
        func primary()->String? {
            switch nav.tab {
            case .home:return first("home.continue.") ?? first("home.accounts") ?? first("home.recent.")
            case .library:
                return first("library.search") ?? scope(focus,hub.query) ?? games() ?? first("library.tools")
            case .store:return first("store.category.") ?? first("store.search")
            case .downloads:return DeckTransferFocus.storage
            }
        }
        guard let id else {return go(primary() ?? here)}
        func header(_ tool: String?=nil)->Bool {
            nav.returnFromHeader=id
            return go(tool.map{bar+$0} ?? (nav.tabsBelowContent ? bar+"search" : here))
        }
        func bottom()->Bool {
            if nav.tabsBelowContent { nav.returnFromHeader=id; return go(here) }
            return true
        }
        if id.hasPrefix(bar) {
            let tabs=DeckNavigation.tabs.map {bar+"tab."+$0.rawValue}
            let tools=[bar+"search",bar+"quick",bar+"settings"]
            let footer=nav.tabsBelowContent && tabs.contains(id)
            if direction == .down || direction == .up {
                guard direction == (footer ? .up : .down) else { return true }
                if let previous=nav.returnFromHeader,focus.hasControl(previous) { return go(previous) }
                return go(primary())
            }
            let items=nav.tabsBelowContent ? (footer ? tabs : tools) : tabs+tools
            guard let index=items.firstIndex(of:id) else {return go(here)}
            return go(items[max(0,min(items.count-1,index+(direction == .right ? 1 : -1)))])
        }
        switch nav.tab {
        case .home:
            let main=id.hasPrefix("home.continue.") || ["home.more","home.details","home.accounts"].contains(id)
            if main,let key=first("home.continue."),let primaryFrame=focus.frame(of:key),
               let more=focus.frame(of:"home.more"),more.minY >= primaryFrame.maxY {
                if id==key && direction == .down { return go(first("home.details") ?? "home.more") }
                if id != key && direction == .up { return go(key) }
            }
            if main && direction == .up {return header(id=="home.more" ? "search" : nil)}
            if id=="home.more" && direction == .right {return header("search")}
            if main && direction == .down, let item=hub.carousel.first(where:{$0.id==nav.spotlight}) ?? hub.carousel.first {
                return go("home.recent."+item.id)
            }
            if id=="home.accounts" && direction == .down { return go("home.import") }
            if id=="home.import" {
                if direction == .up { return go("home.accounts") }
                if direction == .down { return bottom() }
            }
            if id.hasPrefix("home.recent.") {
                if direction == .down {return go("home.library")}
                if direction == .up {return go(primary())}
            }
            if id=="home.library" && direction == .up,let item=hub.carousel.first(where:{$0.id==nav.spotlight}) ?? hub.carousel.first {
                return go("home.recent."+item.id)
            }
            let favorites=first("home.allFavorites") ?? first("home.favorites.")
            let following=store.downloads.isEmpty ? favorites : "home.downloads"
            if id=="home.library" && direction == .down { return go(following) || bottom() }
            if id=="home.downloads" {
                if direction == .up {return go("home.library")}
                if direction == .down {return go(favorites) || bottom()}
            }
            if id=="home.allFavorites" {
                if direction == .up {return go(store.downloads.isEmpty ? "home.library" : "home.downloads")}
                if direction == .down {return go(first("home.favorites.")) || bottom()}
            }
            if id.hasPrefix("home.favorites.") {
                if direction == .up {return go(first("home.allFavorites") ?? (store.downloads.isEmpty ? "home.library" : "home.downloads"))}
                if direction == .down {return bottom()}
            }
        case .downloads:
            // Progress, filters and row ownership can change between presses.
            // Generate keys on demand and inspect only the controls along the route.
            let jobs = store.downloads.lazy.map { DeckTransferFocus.row($0.id) }
            let leading = [DeckTransferFocus.clear, DeckTransferFocus.shortcut].first(where: focus.hasControl)
            if id == leading || id == DeckTransferFocus.filter {
                if direction == .up { return header() }
                if direction == .down { return go(jobs.first(where: focus.hasControl)) || bottom() }
                if direction == (id == leading ? .right : .left) { return go(DeckTransferFocus.storage) }
                return true
            }
            if id == DeckTransferFocus.storage {
                if direction == .left, let leading { return go(leading) }
                if direction == .right, focus.hasControl(DeckTransferFocus.filter) { return go(DeckTransferFocus.filter) }
                if direction == .up {return header("settings")}
                if direction == .down {
                    if store.downloads.isEmpty { return go(DeckTransferFocus.library) }
                    return go(jobs.first(where: focus.hasControl)) || bottom()
                }
            }
            if id == DeckTransferFocus.library {
                if direction == .up {return go(DeckTransferFocus.storage)}
                if direction == .down {return bottom()}
            }
            let current = DeckTransferFocus.primary(id)
            if focus.hasControl(current), let index = jobs.firstIndex(of: current) {
                switch direction {
                case .left:
                    if id != current { return go(jobs[index]) }
                    if let leading { return go(leading) }
                    return true
                case .right:
                    if id == current { return go(jobs[index] + DeckTransferFocus.cancel) }
                    return true
                case .up:
                    return go(jobs[..<index].last(where: focus.hasControl) ?? DeckTransferFocus.storage)
                case .down:
                    return go(jobs[(index + 1)...].first(where: focus.hasControl)) || bottom()
                }
            }
        case .library:
            if id.hasPrefix("library.game.") { return false }
            let tools=libraryTools.filter(focus.hasControl)
            let messages=notices(focus)
            let chips=focus.visibleControls("library.scope.")
            func along(_ row:[String],_ index:Int)->Bool {
                let next=index+(direction == .left ? -1 : 1)
                return row.indices.contains(next) ? go(row[next]) : true
            }
            if let i=tools.firstIndex(of:id) {
                switch direction {
                case .up:return header(id=="library.tools" ? "settings" : "search")
                case .down:return go(scope(focus,hub.query) ?? messages.first ?? games())
                case .left,.right:return along(tools,i)
                }
            }
            if let i=chips.firstIndex(of:id) {
                switch direction {
                case .up:return go(tools.first) || header()
                case .down:return go(messages.first ?? games())
                case .left,.right:return along(chips,i)
                }
            }
            if let i=messages.firstIndex(of:id) {
                if direction == .up {return go(i>0 ? messages[i-1] : scope(focus,hub.query) ?? tools.first)}
                if direction == .down {return go(i+1<messages.count ? messages[i+1] : games())}
            }
            if id=="library.empty" {
                if direction == .up {return go(aboveGames(focus,hub.query))}
                if direction == .down {return bottom()}
            }
        case .store:
            if ["store.search","store.clear","store.recent","store.web","store.cart"].contains(id) && direction == .up {
                return header(id=="store.web" ? "settings" : id=="store.cart" ? "quick" : "search")
            }
            if ["store.all","store.retry","store.browser"].contains(id) && direction == .down {return bottom()}
        }
        return false
    }
}
