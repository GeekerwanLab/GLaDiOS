// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// The shelf only exists on the Store tab. The user explicitly submits a
/// search. Typing, including composition in a Chinese IME, stays on-device.
private extension DeckOffer {
    var focusKey:String { "store.game."+String(id) }
}

// A pull belongs to the scroll view for one submission. Keep that view
// stable as its contents update loading, layout and controller focus.
private struct StoreRefresh:ViewModifier {
    let revision:Int
    nonisolated let action:@Sendable () async -> Void

    private struct Pull:View,Equatable {
        let content:StoreRefresh.Content
        let refresh:StoreRefresh
        nonisolated static func == (a:Self,b:Self)->Bool { a.refresh.revision==b.refresh.revision }
        var body:some View {
            ScrollView { content }
                .scrollDismissesKeyboard(.interactively)
                .refreshable(action:refresh.action)
        }
    }
    func body(content:Content)->some View {
        Pull(content:content,refresh:self).equatable()
    }
}

struct DeckStore: View {
    let searchRequest: Int
    @EnvironmentObject private var store: BCDStore
    @EnvironmentObject private var focus: BCDFocus
    @Environment(\.deck) private var m
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var typing:Bool
    @State private var term=""
    @State private var submitted=""
    // This visit only. Drafts, retries and refreshes never populate this list.
    @State private var recent:[String]=[]
    @State private var showingRecent=false
    @State private var selected=DeckShelf.hot
    @State private var feed=DeckShowcase()
    // nil means the current submission has no response yet. A successful search can return [].
    @State private var matches:[DeckOffer]?
    @State private var loading=true
    @State private var issue:DeckShopError?
    private var failure:Bool { issue != nil }
    @State private var web:DeckSteamLink?
    @State private var focusBefore:(enabled:Bool,id:String?)?
    @State private var revision=0
    @State private var fetchEpoch=0
    @State private var owner=UUID()
    private var canRepairFocus:Bool {
        focus.controllerActive && focus.enabled && focus.ownsRoot("store.") && web==nil
    }
    private var filtering: Bool { !submitted.isEmpty }
    private var canClear: Bool { typing || !term.isEmpty || filtering }
    private var interruptedSearch:Bool { filtering && !loading && !failure && matches==nil }
    private var canRetry:Bool { failure || interruptedSearch }
    private var games:[DeckOffer] { filtering ? (matches ?? []) : feed[selected] }
    private var landscape: Bool { m.width > m.height }
    private var split: Bool { !landscape && !filtering && games.count>4 && !m.accessibility && width > 790 && !m.compact }
    private var columns:Int { landscape ? 2 : m.accessibility ? (m.upright ? 1 : 2) : max(2,min(5,Int((width+m.gap)/(m.upright ? 170 : 235)))) }
    private var width:CGFloat { max(1,m.width-2*m.margin) }
    private var address:DeckSteamLink { filtering ? .search(submitted) : .store }
    private func key(_ offer:DeckOffer)->String { offer.focusKey }

    var body:some View {
        ScrollViewReader { reader in
            VStack(alignment:.leading,spacing:m.compact ? 10 : 17) {
                heading.id("store.top")
                if showingRecent { recentSearches }
                bar.id("store.bar")
                content
                footer
            }.padding(.horizontal,m.margin).padding(.top,m.compact ? 7 : 16).padding(.bottom,32)
            .modifier(StoreRefresh(revision:revision) { [revision] in await fetch(revision,true) })
            .onScrollPhaseChange { _,phase in if phase == .interacting { focus.touched() } }
            .onChange(of:typing) { _,active in
                if active { closeRecent() }
            }
            .onChange(of:searchRequest) { _,_ in
                reader.scrollTo("store.top",anchor:.top)
                typing=true
                if focus.controllerActive { focus.focused="store.search" }
            }
            .onChange(of:focus.focused) { old,target in
                repairFocus(previous:old)
                guard focus.controllerActive,let target,target==focus.focused,target.hasPrefix("store.") else {return}
                let category=target.hasPrefix("store.category.")
                let top = ["store.cart","store.search","store.clear","store.recent","store.web"].contains(target) || category
                withAnimation(reduce ? nil : DeckInk.quick) {
                    if category && showingRecent {
                        // A short viewport may not fit the header, history and categories together.
                        reader.scrollTo("store.bar")
                    } else if target == "store.retry" || target == "store.browser" {
                        // Keep the query and failure message in sight when they fit.
                        reader.scrollTo(target)
                    } else {
                        reader.scrollTo(top ? "store.top" : target, anchor: top ? .top : .center)
                    }
                }
            }
            .onChange(of:paths,initial:true) { old,next in
                register(next)
                repairFocus()
                guard canRepairFocus,let id=focus.focused,id.hasPrefix("store.game."),
                      let row=old.firstIndex(where:{$0.contains(id)}),
                      let moved=next.firstIndex(where:{$0.contains(id)}),moved != row else {return}
                reader.scrollTo(id,anchor:.center)
                // The old lazy row can unregister after this update and clear the ring.
                Task { @MainActor [revision] in
                    guard canRepairFocus,focus.focused==nil,self.revision==revision,
                          games.contains(where:{key($0)==id}) else {return}
                    focus.focused=id
                }
            }
            .onDisappear { focus.removeNavigator("store.",owner:owner) }
        }
        .onChange(of: DeckLanguage.current) { _, _ in
            // Preserve the draft and submitted query. Until the new language
            // returns, cancellation must still offer a retry, not an empty page.
            feed = DeckShowcase()
            matches = nil
            loading = true
            issue = nil
            revision &+= 1
        }
        .task(id:revision) { await fetch(revision,revision > 0 && canRetry) }
        .bcdGamePage($opening,from:"Store")
        .bcdCompatibility($review)
        .fullScreenCover(item:$web,onDismiss:restore) { destination in
            DeckSteamWebsite(destination:destination).ignoresSafeArea()
        }
        #if IDECK_PREVIEW
        .onAppear {
            if let q=UserDefaults.standard.string(forKey:"DeckShopTerm") { term=q; submit() }
            if let s=UserDefaults.standard.string(forKey:"DeckShopShelf"), let shelf=DeckShelf(rawValue:s) { selected=shelf }
        }
        #endif
    }

    private var heading:some View {
        let stacked=m.upright || (m.accessibility && m.narrow)
        let layout = stacked ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)) : AnyLayout(HStackLayout(spacing:14))
        return layout {
            HStack(spacing:10) {
                Text(deckText("Steam 商店", "Steam Store"))
                    .font(m.compact ? .title3.bold() : .title.bold()).lineLimit(m.accessibility ? nil : 1)
                    .fixedSize(horizontal:!m.accessibility,vertical:true)
                    .accessibilityAddTraits(.isHeader)
                if stacked { Spacer(); links }
            }
            if !stacked { Spacer(minLength:0) }
            HStack(spacing:5) {
                Button(action:submit) {
                    Image(systemName:"magnifyingglass").font(.system(size:18,weight:.medium)).frame(width:44,height:44)
                }.buttonStyle(.plain).accessibilityLabel(deckText("搜索 Steam", "Search Steam"))
                    .bcdFocusable("store.search") { typing=true }
                let shortPrompt=m.accessibility || (m.narrow && !recent.isEmpty)
                let prompt = shortPrompt ? deckText("搜索", "Search") : deckText("搜索 Steam 商店", "Search Steam Store")
                TextField(prompt, text: $term, prompt: Text(verbatim: prompt).foregroundColor(DeckInk.muted))
                    .submitLabel(.search).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .focused($typing).onSubmit(submit)
                    .frame(minHeight:44).accessibilityLabel(deckText("搜索 Steam 商店", "Search Steam Store"))
                    .accessibilityIdentifier("store.query")
                if canClear {
                    Button(action:reset) {
                        Image(systemName:"xmark.circle.fill").symbolRenderingMode(.hierarchical)
                            .font(.system(size:21))
                            .frame(width:44,height:44)
                    }.accessibilityLabel(deckText("清除搜索", "Clear Search")).bcdFocusable("store.clear",action:reset)
                }
                if !recent.isEmpty {
                    DeckIcon(symbol:"clock.arrow.circlepath",label:deckText("最近搜索", "Recent Searches"),
                             selected:showingRecent,size:44,action:toggleRecent)
                        .bcdFocusable("store.recent",action:toggleRecent)
                        .accessibilityIdentifier("store.recent")
                }
            }
            .padding(.horizontal,7)
            .frame(maxWidth:stacked ? .infinity : m.narrow ? 262 : 334)
            .background(.white.opacity(0.088),in:Capsule())
            .overlay(Capsule().strokeBorder(typing ? DeckInk.active : DeckInk.line,lineWidth:typing ? 1.5 : 0.6))
            if !stacked { links }
        }
    }

    private var recentSearches:some View {
        VStack(spacing:0) {
            ForEach(Array(recent.enumerated()),id:\.offset) { index,query in
                let id="store.recent."+String(index)
                let run={ term=query; submit() }
                Button(action:run) {
                    HStack {
                        Image(systemName:"magnifyingglass").foregroundStyle(DeckInk.muted).accessibilityHidden(true)
                        Text(verbatim:query).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength:0)
                    }.padding(.horizontal,14).frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(DeckPress()).bcdFocusable(id,action:run)
                    .accessibilityIdentifier(id).id(id)
            }
            Divider()
            Button(action:clearRecent) {
                Label(deckText("清空最近搜索", "Clear Recent Searches"),systemImage:"trash")
                    .font(.subheadline).frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(DeckPress()).foregroundStyle(DeckInk.muted)
                .bcdFocusable("store.recent.clear",action:clearRecent)
                .accessibilityIdentifier("store.recent.clear").id("store.recent.clear")
        }.background(DeckInk.panel,in:RoundedRectangle(cornerRadius:16))
    }

    private var links: some View {
        HStack(spacing:1) {
            DeckIcon(symbol:"cart",label:deckText("Steam 购物车", "Steam Cart"),size:44) { present(.cart) }
                .bcdFocusable("store.cart") { present(.cart) }
                .accessibilityIdentifier("store.cart")
            DeckIcon(symbol:"globe",label:deckText("打开 Steam 官网", "Open Steam Website"),size:44) { present(.store) }
                .bcdFocusable("store.web") { present(.store) }
                .accessibilityIdentifier("store.web")
        }.padding(.horizontal,4).deckControlGroup()
    }
    private func categoryTitle(_ shelf: DeckShelf) -> String {
        guard m.upright && !DeckLanguage.isChinese else { return shelf.title }
        switch shelf {
        case .hot: return m.width < 380 ? "Top" : "Top Sellers"
        case .sale: return "Deals"
        case .new: return "New"
        case .soon: return "Upcoming"
        }
    }

    private var bar:some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    if filtering {
                        Text(verbatim:"“\(submitted)”").font(.headline).lineLimit(1)
                        if !loading && !canRetry { Text(deckText("\(games.count) 项", "Results: \(games.count)")).foregroundStyle(DeckInk.muted).font(.subheadline) }
                    } else {
                        ForEach(DeckShelf.allCases) { shelf in
                            let active=selected == shelf
                            Button { selected=shelf } label: {
                                DeckFilterLabel(title: categoryTitle(shelf), selected: active, inset: m.upright ? 10 : 17)
                            }.buttonStyle(DeckPress())
                            .accessibilityLabel(Text(verbatim:shelf.title))
                            .accessibilityAddTraits(active ? [.isSelected] : [])
                            .bcdFocusable("store.category."+shelf.rawValue) { selected=shelf }
                            .id("store.category."+shelf.rawValue)
                        }
                    }
                    if loading { ProgressView().padding(.leading,5) }
                }.padding(.vertical,3)
            }.scrollIndicators(.hidden)
            .onChange(of:focus.focused, initial:true) { _,id in
                guard focus.controllerActive,let id,id.hasPrefix("store.category.") else {return}
                withAnimation(reduce ? nil : DeckInk.quick) { reader.scrollTo(id,anchor:.center) }
            }
        }
    }

    private func reload(_ id:String)->some View {
        let retry={
            guard !loading && canRetry else {return}
            revision &+= 1
        }
        return DeckAction(name:deckText("重新载入", "Reload"),symbol:"arrow.clockwise",tone:.subdued,small:true,action:retry)
            .bcdFocusable(id,action:retry).id(id)
    }

    @ViewBuilder private var content:some View {
        if failure && !games.isEmpty {
            Text((issue?.title ?? deckText("刷新失败", "Refresh Failed"))+deckText("。当前展示上次载入的内容。", ". Showing the last results.")).foregroundStyle(DeckInk.muted)
            if !loading { reload("store.refresh") }
        }
        if games.isEmpty {
            VStack(spacing:m.compact ? 8 : 15) {
                if loading {
                    Text(deckText("正在连接 Steam…", "Connecting to Steam…")).foregroundStyle(DeckInk.muted)
                } else {
                    if !interruptedSearch {
                        Image(systemName:failure ? "wifi.exclamationmark" : "magnifyingglass")
                            .font(m.compact ? .title2 : .largeTitle)
                            .foregroundStyle(failure ? DeckInk.warning : DeckInk.active)
                            .accessibilityHidden(true)
                        Text(issue?.title ?? deckText("没有找到相关游戏", "No games found")).font(.title3.bold())
                            .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                    }
                    if let issue {
                        Text(issue.detail)
                            .multilineTextAlignment(.center).font(.subheadline).foregroundStyle(DeckInk.muted)
                    }
                    let actions=m.stackActions ? AnyLayout(VStackLayout(spacing:12)) : AnyLayout(HStackLayout(spacing:12))
                    actions {
                        if canRetry { reload("store.retry") }
                        DeckAction(name:filtering ? deckText("在 Steam 搜索", "Search on Steam") : deckText("打开 Steam 商店", "Open Steam Store"),symbol:"safari",small:true) { present(address) }
                            .bcdFocusable("store.browser") {present(address)}
                    }
                }
            }.frame(maxWidth:.infinity,minHeight:m.compact ? 136 : 185).padding(.vertical,12)
        } else {
            if split {
                let first=floor((width-m.gap)*0.565)
                let height=first/2.05+54
                HStack(spacing:m.gap) {
                    card(games[0],.feature).frame(width:first,height:height)
                    VStack(spacing:10) {
                        ForEach(games[1...3]) { offer in
                            card(offer,.compact).frame(height:(height-20)/3)
                        }
                    }
                }
            }
            let rowMode=landscape && !m.accessibility
            let shelves=games.dropFirst(split ? 4 : 0)
            // A scrolled lazy grid can leave all remaining cards unmounted after
            // a large shrink. Include the row count in its layout identity.
            let rows=(shelves.count+columns-1)/columns
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:m.gap),count:columns),spacing:m.gap) {
                ForEach(shelves,id:\.focusKey) { offer in
                    if rowMode {
                        card(offer,.compact).frame(height:max(84,min(161,(width-m.gap)/9)))
                    } else { card(offer,.standard) }
                }
            }.scrollTargetLayout().id("store.layout.\(rowMode).\(columns).\(rows)")
        }
    }
    private func card(_ item:DeckOffer,_ format:DeckShopRow.Format) -> some View {
        let game=store.deck.item("steam."+String(item.id))?.game
        let id=key(item)
        return DeckShopRow(game:item,format:format,owned:game != nil,coming:!filtering && selected == .soon,key:id) {
            present(.product(item.id))
        }
        .contextMenu {
            Button { present(.product(item.id)) } label: { Label(deckText("在 Steam 中查看", "View on Steam"),systemImage:"safari") }
            if let game {
                Button { opening=game } label: {Label(deckText("在游戏库中查看", "View in Library"),systemImage:"books.vertical")}
                Button { review=game } label: {Label(deckText("查看兼容性", "View Compatibility"),systemImage:"checkmark.seal")}
            }
        }.id(id)
    }
    @State private var opening:BCDGame?
    @State private var review:BCDGame?
    private var footer:some View {
        VStack(alignment:.leading,spacing:14) {
            if !games.isEmpty {
                Button { present(address) } label: {
                    Label(filtering ? deckText("在 Steam 查看全部结果", "See All Results on Steam") : deckText("在 Steam 浏览更多游戏", "Browse More on Steam"),systemImage:"safari")
                        .frame(minHeight:44).multilineTextAlignment(.leading)
                }.bcdFocusable("store.all") { present(address) }
                    .font(.subheadline.weight(.medium)).foregroundStyle(DeckInk.active)
            }
            Text(deckText("登录和购买由 Steam 官网处理。标价仅供参考，实际价格和可用地区以 Steam 结算页为准。",
                    "Steam handles sign-in and purchases on its website. Confirm final prices and regional availability at checkout."))
                .font(.footnote).foregroundStyle(DeckInk.muted).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,5)
    }
    private func toggleRecent() {
        typing=false
        showingRecent.toggle()
        if canRepairFocus { focus.focused=showingRecent ? "store.recent.0" : "store.recent" }
    }
    private func closeRecent() {
        guard showingRecent else {return}
        showingRecent=false
        if canRepairFocus { focus.focused="store.search" }
    }
    private func clearRecent() {
        closeRecent()
        recent.removeAll()
    }
    private func submit() {
        closeRecent()
        let q=DeckSteamLink.clean(term)
        if q.isEmpty && !filtering { typing=true;return }
        typing=false
        term=q
        // Repeated confirmation must not cancel a matching search, retry or pull.
        if loading && q==submitted {return}
        // Repeating the same search is a refresh. Keep its last response until
        // the replacement arrives, but never show it under a different term.
        if q != submitted { matches=nil }
        submitted=q
        if !q.isEmpty {
            recent.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
            recent.insert(q,at:0)
            if recent.count>3 { recent.removeLast() }
        }
        loading=true
        issue=nil
        revision &+= 1
    }
    private func reset() {
        closeRecent()
        typing=false;term=""
        if focus.controllerActive { focus.focused="store.search" }
        if filtering { submit() }
    }
    @MainActor private func fetch(_ token:Int,_ force:Bool) async {
        guard !Task.isCancelled,token==revision else {return}
        let q=submitted
        fetchEpoch &+= 1
        let epoch=fetchEpoch
        var current:Bool { token==revision && q==submitted && epoch==fetchEpoch }
        loading=true
        // Cancellation must reveal the previous page without ending a newer request.
        defer { if current { loading=false } }
        do {
            #if IDECK_PREVIEW
            let next:DeckShowcase
            if let fixture=try DeckFixtures.shop(term:q) { next=fixture }
            else { next=try await DeckShopClient.shared.load(term:q,refresh:force) }
            #else
            let next=try await DeckShopClient.shared.load(term:q,refresh:force)
            #endif
            guard !Task.isCancelled,current else {return}
            if q.isEmpty { feed=next } else { matches=next[.hot] }
            issue=nil
        } catch {
            guard !Task.isCancelled,current else {return}
            issue=DeckShopError.classify(error)
        }
    }
    private func present(_ link:DeckSteamLink) {
        guard web == nil else { return }
        typing=false
        focusBefore=(focus.enabled,focus.controllerActive ? focus.focused : nil)
        focus.enabled=false
        web=link
    }
    private func restore() {
        guard let before=focusBefore else {return}
        focusBefore=nil
        focus.enabled=before.enabled
        repairFocus(previous:before.id,returning:true)
    }
    // A lazy card can lose its frame while still in the results. Only replace
    // selections that are no longer part of the current page.
    private func repairFocus(previous:String?=nil,returning:Bool=false) {
        guard canRepairFocus,let id=focus.focused ?? previous,id.hasPrefix("store.") else {return}
        let valid:Bool
        switch id {
        case "store.clear":valid=canClear
        case "store.retry":valid=games.isEmpty && !loading && canRetry
        case "store.refresh":valid = !games.isEmpty && !loading && failure
        case "store.browser":valid=games.isEmpty && !loading
        case "store.all":valid = !games.isEmpty
        case _ where id.hasPrefix("store.category."):valid = !filtering
        case _ where id.hasPrefix("store.game."):valid=games.contains { key($0)==id }
        default:valid=true
        }
        if !valid {
            focus.focused=games.first.map(key) ?? (filtering ? "store.search" : "store.category."+selected.rawValue)
        } else if returning && focus.focused==nil {
            focus.focused=id
        }
    }
    private var paths:[[String]] {
        let all=games.map(key)
        let n=split ? 4 : 0
        var rows=split ? [[all[0],all[1]],[all[0],all[2]],[all[0],all[3]]] : []
        for i in stride(from:n,to:all.count,by:columns) {
            rows.append(Array(all[i..<min(all.count,i+columns)]))
        }
        return rows
    }
    private func register(_ paths:[[String]]) {
        let hero=split
        focus.setNavigator("store.",owner:owner) { [weak focus] direction in
            guard let focus,let id=focus.focused else {return false}
            let links=["store.search","store.clear","store.recent","store.cart","store.web"].filter(focus.hasControl)
            let history=showingRecent ? recent.indices.map{"store.recent."+String($0)}+["store.recent.clear"] : []
            let shelves=DeckShelf.allCases.map{"store.category."+$0.rawValue}.filter(focus.hasControl)
            let active="store.category."+selected.rawValue
            let tab=shelves.contains(active) ? active : (shelves.first ?? history.last ?? "store.search")
            let fallback=["store.retry","store.browser"].filter(focus.hasControl)
            let footer=["store.all"].filter(focus.hasControl)
            @MainActor func linear(_ ids:[String],up:String?,down:String?)->Bool {
                guard let i=ids.firstIndex(of:id) else {return false}
                let target:String?
                switch direction {
                case .left:target=i>0 ? ids[i-1] : id
                case .right:target=i+1<ids.count ? ids[i+1] : id
                case .up:target=up
                case .down:target=down
                }
                if let target {focus.focused=target}
                return true
            }
            let refresh=focus.hasControl("store.refresh") ? "store.refresh" : nil
            let first=paths.first?.first
            let content=refresh ?? first ?? fallback.first ?? footer.first
            let below=shelves.isEmpty ? content : tab
            if linear(links,up:nil,down:history.first ?? below) {return true}
            if let i=history.firstIndex(of:id) {
                switch direction {
                case .up:focus.focused=i>0 ? history[i-1] : "store.recent"
                case .down:focus.focused=i+1<history.count ? history[i+1] : (below ?? id)
                case .left,.right:break
                }
                return true
            }
            if linear(shelves,up:history.last ?? "store.search",down:content) {return true}
            if let refresh,linear([refresh],up:tab,down:first) {return true}
            if linear(fallback,up:tab,down:footer.first) {return true}
            if linear(footer,up:paths.last?.first ?? fallback.first ?? tab,down:nil) {return true}
            guard let y=paths.firstIndex(where:{$0.contains(id)}),let x=paths[y].firstIndex(of:id) else {return false}
            var row=y, col=x
            switch direction {
            case .up:row-=1
            case .down:row += hero && y == 0 && x == 0 ? 3 : 1
            case .left:col-=1
            case .right:col+=1
            }
            guard row>=0 else {focus.focused=refresh ?? tab;return true}
            guard row<paths.count else {
                if let last=footer.first {focus.focused=last}
                return true
            }
            if row != y { col=min(paths[row].count-1,col) }
            guard paths[row].indices.contains(col) else {return true}
            focus.focused=paths[row][col]
            return true
        }
    }
}
