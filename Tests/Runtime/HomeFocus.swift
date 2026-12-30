// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import AppKit
import Observation

// The probe uses local actions and simple labels. Nothing launches or receives hardware input.
enum BCDDuoFeatures { static let active = false }
enum BCDFocusSteppers { static func step(_ id: String?, _ d: BCDMove) -> Bool { false } }
struct DeckFocusReveal: View {
    let key: String
    let animate: Bool
    var body: some View { Color.clear }
}
struct DeckMetrics {
    let margin:CGFloat=12,bar:CGFloat=34,headerHeight:CGFloat=38,width:CGFloat=940,height:CGFloat=860,gap:CGFloat=6
    let upright=false,compact=true,stackActions=false,accessibility=false
}
struct Game: Identifiable { let id: String }
@MainActor @Observable final class DeckItem: Identifiable {
    nonisolated let id: String
    var game: Game { Game(id:id) }
    init(_ id:String) { self.id=id }
}
enum DeckScope: String { case all,pinned }
struct DeckQuery { var scope = DeckScope.all; var collection:String? }
struct Collections { var favorites=Set<String>() }
@MainActor @Observable final class DeckHub {
    var carousel=[DeckItem]()
    var favorites=[DeckItem]()
    var ready:[DeckItem] { carousel }
    var results:[DeckItem] { carousel }
    var otherFavorites = Set<String>()
    var collections:Collections { Collections(favorites:otherFavorites.union(favorites.map(\.id))) }
    var query=DeckQuery()
}
enum BCDTab: String { case home,library,store,downloads }
@MainActor @Observable final class DeckNavigation {
    static let tabs:[BCDTab]=[.home,.library,.store,.downloads]
    var tab=BCDTab.home
    var tabsBelowContent=false
    var returnFromHeader:String?
    var spotlight:String?
    var opened: Game?
    var scrolledHome=false
    func library(_ h:DeckHub,_ scope:DeckScope = .all) { tab = .library }
}
@MainActor final class BCDStore: ObservableObject {
    struct Download { let id:String }
    @Published var downloads=[Download(id:"pending")]
    let deck=DeckHub()
}
@MainActor final class Events {
    var menu:String?
    var cpu:Int?
    var library=0
    var focusChanges=0
    func showCard(_ id:String) { menu=id }
}
enum BCDStyle { static let lavender = Color.orange }
extension EnvironmentValues {
    @Entry var deckSearchTarget: String? = nil
    @Entry var deck=DeckMetrics()
    @Entry var bcdMenu:Events? = nil
}
extension View { func deckControlGroup()->some View { self } }
typealias DeckPress=PlainButtonStyle
struct DeckAction: View {
    enum Tone { case play,primary,subdued }
    let name:String,symbol:String,tone:Tone,small:Bool,fill:Bool,floating:Bool
    let action:()->Void
    var body: some View { Button(action:action){Text(verbatim:name).frame(width:100,height:44)} }
}
struct DeckIcon: View {
    let symbol:String,label:String,size:CGFloat
    let action:()->Void
    var body: some View { Button(action:action){Text(verbatim:label).frame(width:100,height:44)} }
}
struct DeckHeading: View { let text:String; var body:some View { Text(verbatim:text) } }
struct DeckPoster: View {
    let item:DeckItem
    let current:Bool
    let compact:Bool
    let identifier:String
    let action:()->Void
    var body:some View {
        Button(action:action){Text(verbatim:item.id).frame(height:64)}
            .bcdFocusable(identifier,action:action)
    }
}
struct DeckLibraryShortcut: View {
    @Environment(\.bcdMenu) private var events
    var body:some View { Text("Library").bcdFocusable("home.library"){ events?.library += 1 }.id("home.library") }
}
struct DeckDownloadShortcut: View {
    var body:some View { Text("Downloads").bcdFocusable("home.downloads"){}.id("home.downloads") }
}
struct DeckWelcome: View {
    var body:some View {
        VStack {
            Text("Welcome").bcdFocusable("home.accounts"){}
            Text("Import").bcdFocusable("home.import"){}
        }
    }
}
typealias BCDGame = Game

@main @MainActor enum Probe {
    private static func downloadRoute() {
        typealias Key = DeckTransferFocus
        let nav = DeckNavigation(), store = BCDStore(), focus = BCDFocus()
        nav.tab = .downloads
        focus.scope(to: "downloads.")
        func attach(_ key: String) {
            let owner = UUID()
            focus.setAction(key, {}, owner: owner)
            focus.register(key, frame: CGRect(x: 1, y: 1, width: 24, height: 24), owner: owner)
        }
        let ids = ["steam.1", "steam.2", "epic.sample.cancel", "steam.3", "steam.3", "gog.4"]
        store.downloads = ids.map { .init(id: $0) }
        // Only two rows are registered. Skip hidden and ambiguous jobs, in both directions.
        let first = Key.row(ids[2]), last = Key.row(ids[5])
        for key in [Key.storage, first, first + Key.cancel, last, last + Key.cancel] { attach(key) }
        func step(_ direction: BCDMove, _ expected: String, changes: Int = 1) {
            var count = 0
            let observer = focus.$focused.dropFirst().sink { _ in count += 1 }
            let handled = DeckShellRoute.move(direction, from: focus.focused, focus: focus, nav: nav, store: store)
            observer.cancel()
            precondition(handled && focus.focused == expected && count == changes, "Download route to " + expected)
        }
        focus.preview(focused: Key.storage)
        step(.down, first)
        step(.left, first, changes: 0)
        step(.right, first + Key.cancel)
        step(.right, first + Key.cancel, changes: 0)
        step(.down, last)
        step(.down, last, changes: 0)
        step(.up, first)
        step(.up, Key.storage)
        store.downloads.reverse()
        step(.down, last)
        step(.down, first)
        attach(Key.clear)
        step(.left, Key.clear)
        step(.down, last)
        store.downloads.removeFirst()
        precondition(!DeckShellRoute.move(.right, from: last, focus: focus, nav: nav, store: store))
    }

    static func main() {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let nav=DeckNavigation(),store=BCDStore(),f=BCDFocus(),events=Events()
        let a=DeckItem("a"),b=DeckItem("b"),c=DeckItem("c")
        let hub=store.deck
        hub.carousel=[a,b,c]
        hub.favorites=[a,b]
        f.scope(to:"home.")
        f.deckRoute={ [weak f] id, dir in
            guard let f else { return false }
            return DeckShellRoute.move(dir,from:id,focus:f,nav:nav,store:store)
        }
        let root=VStack {
            Text("Search").bcdFocusable("deck.header.search"){}
            DeckHome()
            SampleDetail(events:events)
        }.coordinateSpace(name:BCDFocus.space).environment(\.bcdMenu,events)
         .environment(hub).environment(nav).environmentObject(f).environmentObject(store)
        let host=NSHostingView(rootView:root)
        host.sizingOptions=[]
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:940,height:1020),styleMask:.borderless,backing:.buffered,defer:true)
        window.isReleasedWhenClosed=false
        window.contentView=host
        func settle() {
            for _ in 0..<7 {
                host.needsLayout=true
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.012))
            }
            precondition(!window.isVisible && !window.isKeyWindow)
        }
        defer { window.close() }

        // An optional list of groups lets individual fixes be verified separately.
        let only = Set(CommandLine.arguments.dropFirst())
        if only.isEmpty || only.contains("download-route") { downloadRoute() }
        var failures = 0
        func expect(_ group: String, _ result: Bool, _ reason: String) {
            guard (only.isEmpty || only.contains(group)) && !result else { return }
            print(group, reason)
            failures += 1
        }
        func step(_ event: () -> Void) {
            event()
            settle()
        }
        func point(_ id: String) { step { f.preview(focused: id) } }
        func press() { step { f.press(.a) } }
        func open() { step { f.openLayer("game.") } }
        func close() { step { f.closeLayer("game.") } }
        func edge(_ direction: BCDMove) {
            let previous = f.focused
            events.focusChanges = 0
            let watch = f.$focused.dropFirst().sink { _ in events.focusChanges += 1 }
            step { for _ in 0..<8 { f.move(direction) } }
            watch.cancel()
            let count = events.focusChanges
            expect("rail-edge", count == 0 && f.focused == previous, "Boundary moved or republished focus")
        }
        settle()
        point("home.recent.a")
        edge(.left)
        step { f.move(.right) }
        step { f.move(.up) }
        step { f.move(.right) }
        press()
        expect("hero-action", f.focused == "home.details" && nav.opened?.id == "b", "Wrong details after moving to B")
        step { f.move(.right) }
        press()
        expect("hero-action", f.focused == "home.more" && events.menu == "b", "Wrong menu after moving to B")

        point("home.favorites.b")
        edge(.right)
        point("home.favorites.a")
        open()
        point("game.edition.check")
        press()
        expect("detail-check", events.cpu == 42, "First press did not start the check")
        press()
        expect("detail-check", events.cpu == nil, "Second press did not cancel the check")
        press()
        expect("detail-check", events.cpu == 42, "Third press did not restart the check")
        close()
        expect("home-return", f.focused == "home.favorites.a", "Existing selection changed")

        open()
        step { hub.favorites = [b] }
        close()
        nav.opened = nil
        press()
        expect("home-return", f.focused == "home.favorites.b" && nav.opened?.id == "b", "Removed selection was restored")
        point("home.favorites.b")
        open()
        step { hub.favorites = [] }
        close()
        press()
        expect("home-return", f.focused == "home.library" && events.library == 1, "No route after removing last favorite")

        point("home.recent.b")
        open()
        step { hub.carousel = [c] }
        close()
        expect("home-return", f.focused == "home.recent.c", "Removed recent card was restored")
        open()
        step { hub.carousel = [] }
        close()
        expect("home-return", f.focused == "home.accounts", "No route on empty home")
        for id in ["home.details", "home.more", "home.library", "home.downloads", "deck.header.search"] {
            step { hub.carousel = [a]; hub.favorites = [a]; nav.spotlight = a.id }
            point(id)
            expect("home-return", f.hasControl(id), "Missing starting control \(id)")
            open()
            step { hub.carousel = []; hub.favorites = [] }
            close()
            let expected = id.hasPrefix("home.") ? "home.accounts" : id
            expect("home-return", f.controllerActive && f.focused == expected && f.hasControl(expected),
                   "No usable selection after removing the last game from \(id)")
        }
        for id in ["home.accounts", "home.import"] {
            point(id)
            open()
            close()
            expect("home-return", f.focused == id && f.hasControl(id), "Moved valid welcome control \(id)")
        }
        func returning(_ id: String, to expected: String, _ change: () -> Void = {}) {
            point(id)
            expect("home-return", f.hasControl(id), "Missing starting control \(id)")
            open()
            step(change)
            close()
            expect("home-return", f.controllerActive && f.focused == expected && f.hasControl(expected),
                   "Expected \(expected) after returning from \(id)")
        }
        for id in ["home.accounts", "home.import"] {
            step { hub.carousel = [] }
            returning(id, to: "home.continue.b") { hub.carousel = [a,b]; nav.spotlight = b.id }
        }
        returning("home.downloads", to: "home.downloads")
        returning("home.downloads", to: "home.library") { store.downloads = [] }
        step { hub.favorites = [a]; hub.otherFavorites = [b.id] }
        returning("home.allFavorites", to: "home.allFavorites")
        returning("home.allFavorites", to: "home.favorites.a") { hub.otherFavorites = [] }
        step { hub.otherFavorites = [b.id] }
        returning("home.allFavorites", to: "home.library") { hub.favorites = [] }
        returning("home.details", to: "home.details") { hub.carousel = [a] }
        nav.opened = nil
        press()
        expect("home-return", nav.opened?.id == a.id, "Details retained the removed game")
        returning("home.more", to: "home.more") { hub.carousel = [b] }
        events.menu = nil
        press()
        expect("home-return", events.menu == b.id, "Menu retained the removed game")
        if failures > 0 { exit(1) }
        print("Home controller focus checks passed")
    }
}
