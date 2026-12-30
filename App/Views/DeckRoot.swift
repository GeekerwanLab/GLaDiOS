import SwiftUI
import Observation

extension BCDTab {
    var deckTitle: String {
        switch self {
        case .home: deckText("主页", "Home")
        case .library: deckText("游戏库", "Library")
        case .store: deckText("商店", "Store")
        case .downloads: deckText("下载", "Downloads")
        }
    }
    var deckIcon: String {
        switch self {
        case .home: "house"
        case .library: "books.vertical"
        case .store: "bag"
        case .downloads: "arrow.down.circle"
        }
    }
}
@MainActor @Observable final class DeckNavigation {
    var tab: BCDTab
    var opened: BCDGame?
    var settings = false
    var section: BCDSettingsSection?
    var search = false
    var storeSearch = 0
    var spotlight: String?
    var scrolledHome=false
    @ObservationIgnored var returnFromHeader: String?
    @ObservationIgnored var tabsBelowContent = false
    @ObservationIgnored var afterQuick: (() -> Void)?
    var quick = false
    var arrange: BCDGame?
    var coversShell:Bool { settings || quick || opened != nil || arrange != nil }

    init(_ initial: BCDTab) { tab = initial }
    func open(_ section: BCDSettingsSection? = nil) {
        self.section = section
        settings = true
    }
    func closeSettings(focus: BCDFocus) {
        guard settings else { return }
        focus.endInput(in: "settings.")
        settings = false
    }
    func find(_ hub: DeckHub) {
        if tab == .store { storeSearch += 1; return }
        if tab == .library && search { search = false; hub.query.text = ""; return }
        if tab != .library { hub.query.show() }
        tab = .library
        search = true
    }
    func library(_ hub: DeckHub, _ scope: DeckScope = .all) {
        hub.query.show(scope)
        search = false
        tab = .library
    }
    static let tabs: [BCDTab] = [.home,.library,.store,.downloads]
    var mainTab: BCDTab { tab }
    func step(_ offset: Int) {
        let all = Self.tabs
        tab = all[((all.firstIndex(of: mainTab) ?? 0) + all.count + offset) % all.count]
    }
}

struct DeckRoot: View {
    let store: BCDStore
    @ObservedObject private var fileInbox = DeckFileInbox.shared
    @StateObject private var focus: BCDFocus
    @State private var nav: DeckNavigation
    @State private var menu = BCDMenuModel()
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var family: BCDLayout { .of(horizontal:horizontal,vertical:vertical) }
    init(store: BCDStore, initial: BCDTab, suppliedFocus: BCDFocus?) {
        self.store = store
        _focus = StateObject(wrappedValue: suppliedFocus ?? BCDFocus())
        _nav = State(initialValue: DeckNavigation(initial))
    }
    var body: some View {
        Group {
            if store.deck.paused {
                Color.black.ignoresSafeArea()
            } else {
                GeometryReader { geo in
                    let safe = geo.safeAreaInsets
                    let metrics = DeckMetrics(width:geo.size.width + safe.leading + safe.trailing,
                                              height:geo.size.height,accessibility:typeSize.isAccessibilitySize,
                                              inset:max(safe.leading,safe.trailing),safeTop:safe.top)
                    shell(metrics)
                        .environment(\.deck,metrics)
                        .ignoresSafeArea(.container,edges:[.horizontal,.top])
                }
                .background(DeckInk.base.ignoresSafeArea())
                .coordinateSpace(name:BCDFocus.space)
                .modifier(BCDMenuHost(model:menu))
                .environment(\.bcdLayout,family)
                .environment(\.bcdMenu,menu)
                .environmentObject(store)
                .environment(store.deck)
                .environment(nav)
                .environmentObject(focus)
                .foregroundStyle(DeckInk.shell)
                .tint(DeckInk.active)
                // Keep the navy library dark without telling the whole window
                // (including the system appearance observer) to become dark.
                .environment(\.colorScheme, .dark)
                .onAppear { [nav] in
                    menu.store=store
                    menu.deckArrange={ [weak nav] in nav?.arrange=$0 }
                    menu.openPage = { [weak nav] in nav?.opened = $0 }
                    focus.enabled = true
                    updateFocus()
                    #if IDECK_PREVIEW
                    if let section=UserDefaults.standard.string(forKey:"DeckSection").flatMap(BCDSettingsSection.init(rawValue:)) { nav.open(section) }
                    if let id = UserDefaults.standard.string(forKey:"DeckOpenID") {
                        nav.opened=store.deck.item(id)?.game
                    }
                    if let text = UserDefaults.standard.string(forKey:"DeckSearch") {
                        nav.library(store.deck)
                        nav.search=true
                        store.deck.query.text=text
                    }
                    if UserDefaults.standard.bool(forKey:"DeckQuick") { nav.quick=true }
                    if UserDefaults.standard.bool(forKey:"DeckSettings") { nav.open() }
                    if UserDefaults.standard.bool(forKey:"DeckOptions") { nav.open(.all) }
                    if UserDefaults.standard.bool(forKey:"DeckUpdates") { nav.open(.updates) }
                    if UserDefaults.standard.bool(forKey:"DeckJITSettings") { nav.open(.jit) }
                    #endif
                }
                .onDisappear {
                    focus.deckRoute=nil
                    menu.openPage=nil
                    menu.deckArrange=nil
                    if store.deck.paused { menu.dismiss() }
                }
                .onChange(of:nav.tab) { before, _ in
                    nav.returnFromHeader=nil
                    nav.scrolledHome=false
                    if before == .library { nav.search=false; store.deck.query.text="" }
                    updateFocus()
                }
                .onChange(of:focus.focused) { _, _ in install() }
                .onChange(of:focus.layerOpen) { _, open in if !open { install() } }
            }
        }
        .statusBarHidden(true)
        .background {
            if focus.controllerActive && !store.deck.paused {
                DeckTouchHandoff(focus:focus).frame(width:0,height:0).allowsHitTesting(false)
            }
        }
        .onChange(of:store.deck.paused) { _, inGame in
            focus.enabled = !inGame
            if inGame {
                BCDArt.shared.purge()
                nav.quick = false
                nav.opened = nil
                nav.arrange = nil
            }
        }
    }

    private func shell(_ m: DeckMetrics) -> some View {
        @Bindable var route = nav
        let showHints = !m.upright && focus.controllerActive && !focus.hints.isEmpty
        return ZStack {
            if nav.tab == .home { DeckInk.base.ignoresSafeArea() }
            else { DeckInk.backdrop.ignoresSafeArea() }
            VStack(spacing:0) {
                ZStack {
                    page
                        .padding(.top,nav.tab == .home ? 0 : m.headerHeight)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .transition(reduce ? .identity : .opacity)
                }
                .clipped()
                .animation(reduce ? nil : .easeOut(duration:0.16), value:nav.tab)
                if m.upright {
                    DeckTabs(footer:true)
                        .padding(.horizontal,14).padding(.vertical,5)
                        .background(LinearGradient(colors:[DeckInk.base.opacity(0.7),DeckInk.base],startPoint:.top,endPoint:.bottom).ignoresSafeArea(edges:.bottom))
                } else if showHints {
                    hints
                }
            }
            .overlay(alignment:.top) { DeckHeader() }
            .onChange(of:m.upright,initial:true) { _,value in nav.tabsBelowContent=value }
            .environment(\.bcdHintBar,showHints)
        }
        .accessibilityHidden(nav.coversShell)
        .bcdGamePage($route.opened, from:nav.tab.deckTitle)
        .onChange(of:nav.opened?.id) { _,opened in if opened == nil { install() } }
        .alert(deckText("接收游戏文件", "Receive Game Files"), isPresented: Binding(get: { fileInbox.message != nil }, set: { if !$0 { fileInbox.message = nil } })) {
            Button(deckText("好", "OK")) { fileInbox.message = nil }
        } message: { Text(fileInbox.message ?? "") }
        #if IDECK_PREVIEW
        .onOpenURL { url in if url.isFileURL { fileInbox.receive(url) } }
        #endif
        .fullScreenCover(isPresented:$route.settings,onDismiss: {
            nav.section = nil
            install()
            BCDPresentation.didClose()
        }) {
            BCDSettingsRoot(store:store,close:{ nav.closeSettings(focus:focus) },section:nav.section)
                .environmentObject(focus)
                .environmentObject(store)
                .environment(\.colorScheme, BCDEdition.colorScheme)
        }
        .sheet(isPresented:$route.quick,onDismiss: {
            let action=nav.afterQuick
            nav.afterQuick=nil
            install()
            action?()
        }) {
            DeckQuick()
        }
        .sheet(item:$route.arrange,onDismiss: { install() }) { game in
            DeckOrganize(game:game)
        }
    }
    @ViewBuilder private var page: some View {
        switch nav.tab {
        case .home: DeckHome()
        case .library: DeckLibrary()
        case .store: DeckStore(searchRequest:nav.storeSearch)
        case .downloads: DeckTransfers()
        }
    }
    private var hints: some View {
        DeckHintStrip(hints: focus.hints.filter { $0.button != .leftShoulder && $0.button != .rightShoulder })
        .opacity(focus.layerOpen ? 0 : 1)
        .padding(.horizontal,22).frame(height:38)
        .overlay(alignment:.top) { Divider() }
    }
    private func updateFocus() {
        focus.deckRoute = { [weak focus,weak nav,weak store] id,move in
            guard let nav,let focus,let store else {return false}
            return DeckShellRoute.move(move,from:id,focus:focus,nav:nav,store:store)
        }
        focus.scope(to:nav.tab.rawValue+".")
        install()
    }
    private func install() {
        guard !focus.layerOpen, !nav.settings, !nav.quick, nav.arrange == nil, nav.opened == nil else { return }
        var list: [(BCDHint, () -> Void)] = [
            (.init(button:.leftShoulder,title:deckText("上一页", "Previous Page")), { [weak nav] in nav?.step(-1) }),
            (.init(button:.rightShoulder,title:deckText("下一页", "Next Page")), { [weak nav] in nav?.step(1) }),
            (.init(button:.a,title:deckText("选择", "Select")), {})
        ]
        if nav.tab != .downloads {
            list.append((.init(button:.y,title:nav.tab == .library && nav.search ? deckText("结束搜索", "End Search") : deckText("搜索", "Search")),{ [weak nav, weak store] in
                if let store { nav?.find(store.deck) }
            }))
        }
        if let id=BCDMenuModel.gameID(focused:focus.focused,store:store) {
            list.append((.init(button:.x,title:deckText("游戏菜单", "Game Menu")),{ [weak menu] in menu?.showCard(id) }))
        }
        if nav.tab != .home {
            list.append((.init(button:.b,title:deckText("返回", "Back")),{ [weak nav, weak store, weak focus] in
                guard let nav else { return }
                if nav.tab == .store,let focus,focus.hasControl("store.recent.clear") { focus.activate("store.recent") }
                else if nav.tab == .store,let focus,focus.hasControl("store.clear") { focus.activate("store.clear") }
                else if nav.search, let store { nav.find(store.deck) } else { nav.tab = .home }
            }))
        }
        list.append((.init(button:.menu,title:deckText("设置", "Settings")),{ [weak nav] in nav?.open() }))
        focus.setHandlers(list)
    }
}

/// Keep the names of actions readable on narrow phones. The two shoulder
/// buttons can share a legend while retaining separate VoiceOver labels.
struct DeckHintStrip: View {
    let hints: [BCDHint]
    var leading = false
    var switchingGroups = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            buttons(compact: false).fixedSize(horizontal: true, vertical: false)
            if let previous = hints.first(where: { $0.button == .leftShoulder }),
               let next = hints.first(where: { $0.button == .rightShoulder }) {
                buttons(compact: true).fixedSize(horizontal: true, vertical: false)
                paired(previous, next)
            } else {
                buttons(compact: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: leading ? .leading : .trailing)
    }

    private func buttons(compact: Bool) -> some View {
        HStack(spacing: compact ? 9 : 20) {
            ForEach(hints) { BCDHintView(hint: $0, compact: compact) }
        }
    }

    private func paired(_ previous: BCDHint, _ next: BCDHint) -> some View {
        HStack(spacing: 9) {
            ForEach(hints) { hint in
                if hint.button == .leftShoulder {
                    HStack(spacing: 4) {
                        Text(verbatim: deckText("LB 或 RB", "LB / RB"))
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(BCDStyle.ground)
                            .padding(.horizontal, 7).frame(minHeight: 24)
                            .background(BCDStyle.text, in: Capsule())
                        Text(switchingGroups ? deckText("切换分组", "Groups") : deckText("切换标签", "Tabs"))
                            .font(BCDStyle.label(12)).foregroundStyle(BCDStyle.text)
                    }
                    .fixedSize()
                    .accessibilityRepresentation {
                        BCDHintView(hint: previous)
                        BCDHintView(hint: next)
                    }
                } else if hint.button != .rightShoulder {
                    BCDHintView(hint: hint, compact: true)
                }
            }
        }
    }
}
