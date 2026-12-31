import SwiftUI

private extension DeckCollections.Folder {
    // ScrollPosition uses the ForEach string ID. Make it match the chip's focus ID.
    var scopeKey: String { "library.scope.folder." + id }
}

struct DeckLibrary: View {
    static var installedOnlyTitle: String { deckText("仅看已安装", "Installed Only") }
    static var macNote: String { deckText("包含仅支持 Intel 的游戏。Steam 双平台游戏可在详情页选择 Mac 版或 Windows 版，其他商店仅下载 Windows 版。",
            "Includes Intel-only games. For games on Steam with both versions, select Mac or Windows on the game page. Other stores only download the Windows version.") }
    static var macEmpty: String { deckText("暂未找到提供 Mac 版的游戏", "No games with a Mac version found") }
    @Environment(\.deck) private var m
    @Environment(DeckNavigation.self) private var nav
    @Environment(\.bcdMenu) private var menu
    @Environment(DeckHub.self) private var hub
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.verticalSizeClass) private var vertical
    @FocusState private var typing: Bool
    @State private var workshop: BCDWorkshopRoute?
    @State private var launcher: BCDLauncherSpec?
    @State private var gridOwner = UUID()
    @State private var filtering = false
    @State private var showingTools=false
    @State private var pendingMenu:(()->Void)?
    @State private var editingCollection=false
    @State private var renaming:DeckCollections.Folder?
    @State private var scopePosition=ScrollPosition(idType:String.self)
    @State private var scopeWidth: CGFloat?
    @State private var previousLastFolder:String?
    @ScaledMetric(relativeTo: .caption) private var captionHeight: CGFloat = 60
    @AppStorage("ideck.library.list") private var list = false
    @AppStorage("ideck.library.sparse") private var roomy = false
    // The keyboard can briefly leave less than 500 pt of height on a tablet.
    // Keep the same scope controls mounted through a search in that window.
    private var inlineScopes:Bool { m.compact && vertical == .compact }
    private var largeRows:Bool { m.accessibility && (m.narrow || m.compact) }
    private var columns:Int {
        guard !list && !largeRows else {return 1}
        let preferred=max(2,m.columns-(roomy ? 1 : 0))
        guard m.compact && !m.accessibility else { return preferred }
        // Leave room for the title and two lines of metadata above the
        // controller hints. The first row also needs its top and focus inset.
        let coverHeight = m.height - m.bar - 52 - 38 - captionHeight - 16
        let coverWidth = max(75, coverHeight / 1.5)
        let fitting = Int(ceil((m.width - 2 * m.margin + m.gap) / (coverWidth + m.gap)))
        return min(9,max(preferred,fitting))
    }
    private var visible: [DeckItem] { hub.results }
    private var collection: DeckCollections.Folder? {
        hub.collections.folders.first { $0.id == hub.query.collection }
    }
    private var workshopAvailable: Bool {
        BCDWorkshopSource.backend?.available == true && store.games.contains { $0.store == .steam && $0.state.isInstalled }
    }
    var body: some View {
        let grid = hub.libraryGrid
        VStack(spacing:0) {
            bar
            if !inlineScopes { filters }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:15) {
                        Color.clear.frame(height:1).id("deck.grid.start")
                        notices
                        if grid.tiles.isEmpty { blank } else { tiles(grid) }
                    }
                    .padding(.horizontal,m.margin)
                    .padding(.bottom,34)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
                .refreshable { store.actions?.refreshLibrary() }
                .onChange(of:hub.query) { _,_ in reader.scrollTo("deck.grid.start",anchor:.top) }
                .onChange(of:focus.focused) { _,id in
                    guard focus.controllerActive,focus.ownsRoot("library."),let id,id.hasPrefix("library.") else { return }
                    if id.hasPrefix("library.game.") || id=="library.empty" { typing=false }
                    guard id.hasPrefix("library.game.") else {
                        withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo("deck.grid.start",anchor:.top) }
                        return
                    }
                    withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id,anchor:.center) }
                }
                .onScrollPhaseChange { _, phase in if phase == .interacting { focus.touched() } }
            }
        }
        .bcdWorkshop($workshop)
        .sheet(isPresented:$showingTools,onDismiss:{
            let task=pendingMenu
            pendingMenu=nil
            task?()
        }) { menuSheet }
        .sheet(isPresented:$filtering) {
            DeckFilterSheet()
        }
        .sheet(item:$launcher) { spec in DeckLauncherSheet(spec:spec) }
        .onAppear {
            updateSearch()
            setGrid(grid)
            scopePosition.scrollTo(id:hub.query.scopeKey,anchor:.center)
        }
        .onDisappear { focus.removeNavigator("library.game.",owner:gridOwner) }
        .onChange(of:nav.search) { _,search in updateSearch(returning:!search) }
        .onChange(of:hub.query.text) { _,text in
            if text.isEmpty && focus.focused=="library.clear" { focus.focused="library.search" }
        }
        .onChange(of:hub.query.collection) { old,current in
            if let old,current==nil,focus.focused=="library.scope.folder."+old { focus.focused=hub.query.scopeKey }
        }
        .onChange(of:columns) { _,_ in setGrid(grid) }
        .onChange(of:grid) { _,next in setGrid(next) }
        // A menu can restore a game that was removed from the current collection.
        .onChange(of:focus.layerOpen) { _,open in if !open { restoreGridFocus(grid) } }
        .sheet(isPresented:$editingCollection,onDismiss:showEditedCollection) {
            DeckOrganize(renaming:renaming)
        }
    }
    private func showEditedCollection() {
        // Wait for the sheet to close and the new chip to be laid out. Keep
        // the game list visible so players can pick games for an empty folder.
        if let renaming {
            scopePosition.scrollTo(id:renaming.scopeKey,anchor:.center)
        } else if let last=hub.collections.folders.last,last.id != previousLastFolder {
            scopePosition.scrollTo(edge:.trailing)
        }
    }
    @ViewBuilder private func tiles(_ grid:DeckLibraryGrid) -> some View {
        let layout = Array(repeating:GridItem(.flexible(),spacing:m.gap,alignment:.top),count:columns)
        let showSize = hub.query.noPlayHistory && hub.query.order == .size
        LazyVGrid(columns:layout,alignment:.leading,spacing:list ? 3 : 21) {
            ForEach(grid.tiles) { tile in
                let item=tile.item
                let activate=gameAction(item.id,tile:tile.id)
                VStack(spacing:0) {
                    if list || largeRows {
                        DeckListItem(item:item,identifier:tile.id,showImage:!largeRows || !list,showSize:showSize,activate:activate)
                    } else {
                        DeckPoster(item:item,showSize:showSize,identifier:tile.id,activate:activate)
                    }
                }.id(tile.id)
            }
        }
        .scrollTargetLayout()
        .padding(.top,6)
    }

    // Actions may outlive a card or its filter. Conflict notices are outside the grid.
    // Swift -O can destroy the second weak capture before a direct call if this factory is inlined.
    @inline(never) private func gameAction(_ id:String,tile:String?=nil) -> () -> Void {
        { [weak hub,weak nav] in
            guard let hub,let item=hub.item(id) else { return }
            if let tile {
                guard hub.isLibraryResult(item,key:tile) else { return }
            } else {
                guard hub.showsSteamNotices,hub.conflictNotices.contains(id) else { return }
            }
            nav?.opened=item.game
        }
    }

    private func updateSearch(returning:Bool=false) {
        typing=nav.search
        guard focus.ownsRoot("library."),focus.controllerActive else { return }
        if nav.search {
            focus.focused="library.search"
        } else if returning && (focus.focused == nil || ["library.clear","library.cancel","library.search"].contains(focus.focused ?? "")) {
            focus.focused=hub.query.scopeKey
        }
    }
    private func setGrid(_ grid:DeckLibraryGrid) {
        restoreGridFocus(grid)
        let cols = columns
        focus.setNavigator("library.game.", owner: gridOwner, recycle: { [weak focus, weak hub, weak grid] id in
            guard focus?.ownsRoot("library.") == true, let hub, !hub.paused,
                  let grid, let i = grid.offsets[id] else { return nil }
            // The filter can publish before SwiftUI installs the replacement grid.
            if hub.isLibraryResult(grid.tiles[i].item, key: id) { return id }
            return hub.results.first.map { "library.game." + $0.id } ?? "library.empty"
        }) { [weak focus,weak hub,weak nav,weak grid] direction in
            guard let focus, let id=focus.focused, let grid, let i=grid.offsets[id] else { return false }
            let last=grid.tiles.count-1
            let target: Int
            switch direction {
            case .up:
                if i<cols {
                    guard let hub else { return false }
                    focus.focused=DeckShellRoute.aboveGames(focus,hub.query)
                    return true
                }
                target=i-cols
            case .down:
                if i/cols == last/cols {
                    if nav?.tabsBelowContent == true {
                        nav?.returnFromHeader=id
                        focus.focused="deck.header.tab.library"
                    }
                    return true
                }
                target=min(last,i+cols)
            case .right: target=cols==1 || i%cols==cols-1 ? i : min(last,i+1)
            case .left: target=i%cols==0 ? i : i-1
            }
            focus.focused=grid.tiles[target].id
            return true
        }
    }
    private func restoreGridFocus(_ grid:DeckLibraryGrid) {
        guard focus.ownsRoot("library."),let current=focus.focused else { return }
        if (current.hasPrefix("library.game.") && grid.offsets[current]==nil) ||
            (current=="library.empty" && !grid.tiles.isEmpty) {
            focus.focused=grid.tiles.first?.id ?? "library.empty"
        }
    }
    private var searchTools: some View {
        @Bindable var catalog = hub
        let showFilter = hub.query.canFilterInstalled || hub.query.scope == .installed
        // The extra button must not push typed text under Clear or Cancel.
        let stacked = m.stackActions
        let layout = stacked ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:7))
        return layout {
            HStack(spacing:7) {
                if showFilter { filterButton }
                HStack(spacing:9) {
                    if !stacked {
                        Image(systemName:"magnifyingglass").foregroundStyle(DeckInk.muted).accessibilityHidden(true)
                    }
                    let prompt = m.accessibility || (m.upright && showFilter)
                        ? deckText("搜索游戏", "Search games")
                        : deckText("搜索中文名、原名或 App ID", "Search by name or App ID")
                    TextField(prompt, text: $catalog.query.text, prompt: Text(verbatim: prompt).foregroundColor(DeckInk.muted))
                        .frame(minHeight:44)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($typing)
                        .submitLabel(.search)
                        .bcdFocusable("library.search"){typing=true}
                        .accessibilityIdentifier("library.search")
                        .onSubmit { typing=false }
                    if !hub.query.text.isEmpty {
                        if !stacked {
                            Text("\(visible.count)").monospacedDigit().font(.footnote).foregroundStyle(DeckInk.muted)
                        }
                        DeckIcon(symbol:"xmark.circle.fill",label:deckText("清空搜索", "Clear Search"),size:44) { hub.query.text="" }
                            .bcdFocusable("library.clear",cornerRadius:16) { hub.query.text="";focus.focused="library.search" }
                    }
                }
                .padding(.leading,13).padding(.trailing,5).frame(minHeight:44)
                .background(.white.opacity(0.085),in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(DeckInk.active.opacity(typing ? 0.7 : 0.22)))
            }
            HStack {
                if stacked {
                    Text(deckText("找到 \(visible.count) 款", "Found \(visible.count)"))
                        .monospacedDigit().font(.footnote).foregroundStyle(DeckInk.muted)
                    Spacer(minLength:4)
                }
                Button(deckText("取消", "Cancel")) { nav.find(hub) }.frame(minWidth:44,minHeight:44).bcdFocusable("library.cancel") { nav.find(hub) }
            }
        }
    }
    private var bar: some View {
        HStack(spacing:7) {
            if nav.search {
                searchTools
            } else {
                if !m.compact || !m.accessibility {
                    Text(verbatim:collection?.name ?? deckText("游戏库", "Library"))
                        .font(m.compact ? .headline : .title.bold()).lineLimit(1).minimumScaleFactor(0.72)
                        .frame(maxWidth:m.compact ? (collection == nil ? 56 : 90) : nil,alignment:.leading)
                        .accessibilityAddTraits(.isHeader)
                    if !largeRows {
                        Text("\(visible.count)").font(.headline.monospacedDigit()).foregroundStyle(DeckInk.muted)
                    }
                }
                if inlineScopes {
                    filters
                } else { Spacer(minLength:3) }
                DeckIcon(symbol:list ? "square.grid.3x3" : "list.bullet",label:list ? deckText("切换为封面视图", "Switch to Grid") : deckText("切换为列表视图", "Switch to List"),size:44) { list.toggle() }
                    .bcdFocusable("library.view",cornerRadius:22) { list.toggle() }
                filterButton
                tools
            }
        }.padding(.horizontal,m.margin)
        .frame(minHeight:m.compact ? 52 : m.upright ? 64 : 76)
    }
    private func showFilters() {
        typing=false
        filtering=true
    }
    private var filterButton: some View {
        Button(action:showFilters) {
            HStack(spacing:6) {
                Image(systemName:"line.3.horizontal.decrease").font(.system(size:19,weight:.medium))
                if !nav.search && !m.narrow && !m.compact {
                    Text(deckText("筛选与排序 · \(hub.query.order.title)", "Filter & Sort · \(hub.query.order.title)")).font(.subheadline.weight(.medium))
                }
            }
            .padding(.horizontal,m.narrow || m.compact ? 0 : 13)
            .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
            .foregroundStyle(hub.query.hasFilters ? DeckInk.active : DeckInk.shell)
            .background(.white.opacity(hub.query.hasFilters ? 0.15 : 0.065),in:Capsule())
            .overlay(alignment:.topTrailing) {
                if hub.query.hasFilters { Circle().fill(DeckInk.active).frame(width:9,height:9).padding(2) }
            }
        }
        .buttonStyle(DeckPress())
        .bcdFocusable("library.filter",cornerRadius:22,action:showFilters)
        .accessibilityLabel(deckText("筛选与排序", "Filter & Sort"))
        .accessibilityValue(Text(verbatim:filterDescription))
    }
    private var filterDescription: String {
        let order = hub.query.order.title
        if hub.query.noPlayHistory {
            return deckText("无游玩记录，按\(order)排序", "No play history, sorted by \(order)")
        }
        if hub.query.installedOnly {
            return deckText("仅看已安装，按\(order)排序", "Installed only, sorted by \(order)")
        }
        return (hub.query.hasFilters ? deckText("已筛选，", "Filtered, ") : "") + order
    }
    private struct Command:Identifiable {
        let id:String
        let title:String
        let icon:String
        let perform:()->Void
        init(_ id:String,_ title:String,_ icon:String,_ run:@escaping ()->Void) {
            self.id=id;self.title=title;self.icon=icon;self.perform=run
        }
        var role:ButtonRole? {id=="remove" ? .destructive : nil}
    }
    // Both the touch menu and the controller sheet use the same actions,
    // including the normal confirmation before removing a collection.
    private var commands:[Command] {
        var items:[Command]=[
            .init("import",deckText("导入本地游戏", "Import Local Game"),"folder.badge.plus") {store.actions?.addGameFromFiles()},
            .init("refresh",deckText("刷新游戏库", "Refresh Library"),"arrow.clockwise") {store.actions?.refreshLibrary()},
            .init("accounts",deckText("管理商店账号", "Manage Store Accounts"),"person.crop.circle") {nav.open(.accounts)}
        ]
        if !list && !largeRows {
            items.append(.init("size",roomy ? deckText("紧凑封面", "Smaller Covers") : deckText("放大封面", "Larger Covers"),"arrow.up.left.and.arrow.down.right") {roomy.toggle()})
        }
        return items
    }
    private var extras:[Command] {
        var items:[Command]=[]
        if workshopAvailable {items.append(.init("workshop",deckText("Steam 创意工坊", "Steam Workshop"),"hammer") {workshop = .area})}
        if BCDLauncherModel.shared.available {
            for app in BCDLauncherSpec.shown {
                items.append(.init("launcher."+app.id,app.title,"macwindow") {launcher=app})
            }
        }
        return items
    }
    private var organization:[Command] {
        var items:[Command]=[]
        items.append(.init("new",deckText("新建合集", "New Collection"),"rectangle.stack.badge.plus") {
            renaming=nil
            previousLastFolder=hub.collections.folders.last?.id
            editingCollection=true
        })
        if let collection {
            items.append(.init("rename",deckText("重命名合集", "Rename Collection"),"pencil") {
                renaming=collection
                editingCollection=true
            })
            items.append(.init("remove",deckText("移除合集", "Remove Collection"),"trash") {
                menu?.confirm(.init(title:deckText("移除合集「\(collection.name)」？", "Remove “\(collection.name)”?"),message:deckText("游戏和存档都会保留。", "Your games and saves will be kept."),
                                    confirm:deckText("移除合集", "Remove Collection"),destructive:true,defaultCancel:true)) {
                    hub.changeCollections(expecting: collection) { $0.remove(collection.id) }
                }
            })
        }
        return items
    }
    private func commandRows(_ commands:[Command]) -> some View {
        ForEach(commands) { command in
            let run={pendingMenu=command.perform;showingTools=false}
            Button(role:command.role,action:run) { Label(command.title,systemImage:command.icon) }
                .deckFocus("deck.tools."+command.id,action:run)
                .accessibilityLabel(Text(verbatim:command.id=="launcher.battlenet" ? deckText("暴雪战网", "Battle.net") : command.title))
        }
    }
    private var menuSheet: some View {
        let library=commands, folders=organization, more=extras
        return DeckMenuSheet(title:deckText("游戏库工具", "Library Tools"),prefix:"deck.tools.",order:(library+folders+more).map(\.id),done:deckText("取消", "Cancel")) {
            DeckSheetGroup { commandRows(library) }
            DeckSheetGroup(title:deckText("合集", "Collections")) { commandRows(folders) }
            if !more.isEmpty { DeckSheetGroup(title:deckText("扩展", "More")) { commandRows(more) } }
        }
    }
    private var tools: some View {
        DeckIcon(symbol:"ellipsis",label:deckText("游戏库工具", "Library Tools"),size:44,outlined:true) { showingTools=true }
            .bcdFocusable("library.tools",cornerRadius:22) { showingTools=true }
    }
    private var focusedScope: String? {
        guard focus.controllerActive, let id = focus.focused, id.hasPrefix("library.scope.") else { return nil }
        return id
    }
    private var scopeInset: CGFloat { m.compact ? 5 : m.margin }
    private var scopeLimit: CGFloat { max(44, (scopeWidth ?? m.width) - 2 * scopeInset) }
    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing:9) {
                ForEach(DeckScope.allCases,id:\.self) { type in
                    if type != .needsAttention || hub.needsAttention>0 || hub.query.scope == type {
                        chip(type.title,selected:collection==nil && hub.query.scope==type,
                             id:"library.scope.type."+type.rawValue) {
                            hub.query.select(scope:type)
                        }
                    }
                }
                ForEach(hub.collections.folders, id: \.scopeKey) { folder in
                    chip(folder.name,selected:hub.query.collection==folder.id,
                         id:folder.scopeKey) {
                        hub.query.select(collection:folder.id)
                    }
                }
            }.scrollTargetLayout().padding(.horizontal,scopeInset).padding(.vertical,4)
        }
        .scrollIndicators(.hidden)
        // In compact landscape the title and tools share this row.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { scopeWidth = $0 }
        .scrollPosition($scopePosition)
        .onChange(of:hub.query.scopeKey) { _,key in
            scopePosition.scrollTo(id:key,anchor:.center)
        }
        .onChange(of: focusedScope, initial: true) { _, id in
            guard let id else { return }
            let controls = focus.visibleControls("library.scope.")
            if id == controls.first {
                scopePosition.scrollTo(edge: .leading)
            } else if id == controls.last {
                scopePosition.scrollTo(edge: .trailing)
            } else {
                withAnimation(reduce ? nil : .easeOut(duration: 0.14)) {
                    scopePosition.scrollTo(id: id, anchor: .center)
                }
            }
        }
        .onScrollPhaseChange { old, phase in
            // A centering animation can finish after the controller has
            // already reached another chip. Never correct a manual scroll.
            guard old == .animating, phase == .idle, let id = focusedScope else { return }
            scopePosition.scrollTo(id: id, anchor: .center)
        }
    }
    private func chip(_ title:String, selected:Bool,id:String,action:@escaping ()->Void) -> some View {
        Button(action:action) {
            DeckFilterLabel(title: title, selected: selected, inset: m.compact ? 11 : 15)
                .frame(maxWidth: scopeLimit)
        }.buttonStyle(DeckPress()).bcdFocusable(id,cornerRadius:19,action:action)
        .id(id)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
    @ViewBuilder private var notices: some View {
        if hub.query.scope == .nativeMac && !visible.isEmpty {
            Text(verbatim:Self.macNote)
                .font(.subheadline).foregroundStyle(DeckInk.muted)
        }
        if let source = hub.query.source, let store=BCDStoreFront(rawValue:source) {
            Button(action:removeSource) {
                Label(store.title,systemImage:"xmark.circle").frame(minHeight:44)
            }
            .accessibilityLabel(deckText("取消来源筛选，\(store.title)", "Clear source filter, \(store.title)"))
            .bcdFocusable("library.source",action:removeSource)
        }
        if hub.showsSteamNotices {
            if let steam=store.accounts.first(where:{$0.store == .steam && $0.available}),steam.name==nil {
                DeckAction(name:deckText("登录 Steam", "Sign In to Steam"),symbol:"person.crop.circle",small:true){ store.actions?.signIn(.steam) }
                    .bcdFocusable("library.signin"){ store.actions?.signIn(.steam) }
            }
            ForEach(hub.conflictNotices,id:\.self) { id in
                if let item=hub.item(id) {
                    let activate=gameAction(id)
                    Button(action:activate) {
                        Label(deckText("\(item.game.title) 的本地存档和 Steam 云存档不同，点此检查", "Local and Steam Cloud saves for \(item.game.title) differ. Tap to review."),systemImage:"exclamationmark.icloud")
                            .foregroundStyle(DeckInk.warning).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                    }.bcdFocusable("library.conflict."+id,action:activate)
                }
            }
        }
    }
    private func removeSource() {
        hub.query.source=nil
        if focus.focused=="library.source" { focus.focused=nav.search ? "library.search" : "library.filter" }
    }
    private var blank: some View {
        // On a short search viewport, keep the recovery button above the tab bar.
        let compact = nav.search && (m.height < 500 || m.stackActions)
        return VStack(spacing:compact ? 10 : 18) {
            if hub.query.noPlayHistory {
                DeckBlank(title:deckText("没有匹配的游戏", "No matches"),
                          note:deckText("会保留搜索词和其他筛选条件。", "Your search and other filters will stay in place."),
                          symbol:"line.3.horizontal.decrease",compact:compact)
            } else if hub.query.installedOnly {
                DeckBlank(title:deckText("没有匹配的已安装游戏", "No matching installed games"),
                          note:deckText("关闭后会保留搜索词和其他筛选条件。", "Your search and other filters will stay in place."),
                          symbol:"line.3.horizontal.decrease",compact:compact)
            } else if hub.query.scope == .nativeMac && hub.query.text.isEmpty && !hub.query.hasFilters {
                DeckBlank(title:Self.macEmpty,note:deckText("登录商店账号后，下拉刷新游戏库以更新平台信息。", "Sign in to your store account, then pull down to refresh platform information."),
                          symbol:"desktopcomputer",compact:compact)
            } else {
                DeckBlank(title:hub.query.text.isEmpty ? deckText("这里还没有游戏", "No games yet") : deckText("没有匹配的游戏", "No matching games"),
                          note:collection == nil ? deckText("可以切换筛选条件，或刷新已连接的商店。", "Change your filters or refresh connected stores.") : deckText("长按游戏封面，在菜单里选择「管理合集」。", "Press and hold a game cover and choose Manage Collections."),
                          symbol:"rectangle.stack",compact:compact)
            }
            if hub.query.isRestricted {
                let label = if hub.query.noPlayHistory {
                    deckText("包含玩过的游戏", "Include Played Games")
                } else if hub.query.installedOnly {
                    deckText("取消「仅看已安装」", "Turn Off Installed Only")
                } else {
                    deckText("查看全部游戏", "See All Games")
                }
                // The same control can stay mounted while the filter changes.
                let clear = {
                    guard hub.results.isEmpty else { return }
                    if hub.query.noPlayHistory { hub.query.noPlayHistory = false }
                    else if hub.query.installedOnly { hub.query.installedOnly = false }
                    else { nav.library(hub) }
                }
                DeckAction(name:label,symbol:hub.query.installedOnly || hub.query.noPlayHistory ? "xmark.circle" : "books.vertical",
                           tone:.subdued,action:clear)
                    .bcdFocusable("library.empty",action:clear)
            } else {
                DeckAction(name:deckText("导入本地游戏", "Import Local Game"),symbol:"folder.badge.plus") { store.actions?.addGameFromFiles() }
                    .bcdFocusable("library.empty") { store.actions?.addGameFromFiles() }
            }
        }.padding(.vertical,compact ? 4 : 42)
    }
}

private struct DeckLauncherSheet: View {
    let spec:BCDLauncherSpec
    @ObservedObject private var model=BCDLauncherModel.shared
    @EnvironmentObject private var store:BCDStore

    private var order:[String] {
        let status=model.status(spec)
        if status.download != nil { return ["cancel"] }
        if status.handingOver || store.startingJIT == BCDLauncherSpec.gameID(spec.id) { return [] }
        return status.installed ? ["open","reinstall"] : ["install"]
    }

    var body:some View {
        DeckMenuSheet(title:deckText("游戏启动器", "Launchers"),prefix:BCDLauncherPanel.prefix,order:order) {
            BCDLauncherPanel(spec:spec,model:model)
                .frame(maxWidth:.infinity)
        }
    }
}

extension BCDGame {
    // The Installed chip already identifies ready titles. Keep update and repair notices.
    func libraryStatus(showSize: Bool) -> String {
        guard showSize, state.isInstalled, let size, size > 0, size < .max else { return deckState }
        let amount = DeckInstallSpace.bytes(size)
        return state == .ready ? amount : deckState + " · " + amount
    }
}

private struct DeckListItem: View {
    let item:DeckItem
    let identifier:String
    let showImage:Bool
    let showSize:Bool
    let activate:()->Void
    @EnvironmentObject private var focus:BCDFocus
    @Environment(\.deck) private var m
    private var game:BCDGame { item.game }
    var body: some View {
        BCDGameButton(gameID:item.id,tap:activate) {
            let layout=m.accessibility ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
            layout {
                if showImage {
                    BCDGameArt(game:game,kind:.header)
                        .frame(maxWidth:m.accessibility ? .infinity : 100)
                        .frame(height:m.accessibility ? 86 : 48)
                        .clipShape(RoundedRectangle(cornerRadius:6)).accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:5) {
                    DeckLongTitle(text:game.title,active:focus.controllerActive && focus.focused==identifier).font(.headline)
                    Text(verbatim:game.deckSource+"  ·  "+game.libraryStatus(showSize:showSize)).font(.caption).foregroundStyle(DeckInk.muted)
                }
                if !m.accessibility {
                    Spacer()
                    Image(systemName:game.deckStatusSymbol).foregroundStyle(game.deckStatusColor).accessibilityHidden(true)
                }
            }.padding(9).contentShape(Rectangle())
        }.bcdFocusable(identifier,action:activate)
    }
}
