// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import AppKit

typealias BCDGame = Game
extension DeckHub { func item(_ key:String)->DeckItem? { nil } }
extension DeckMetrics { var narrow:Bool { false } }
struct DeckAction: View {
    enum Tone { case primary, subdued }
    let name:String, symbol:String
    var tone:Tone = .primary
    let small:Bool, action:()->Void
    var body:some View { Button(name,action:action) }
}
// Observe just the environment action, independently of the scroll content's updates.
private struct PullProbe:View,Equatable {
    @Environment(\.refresh) var refresh
    static var action:RefreshAction?
    static var updates=0
    nonisolated static func == (lhs:Self,rhs:Self)->Bool { true }
    var body:some View {
        let _=Self.record(refresh)
        Color.clear
    }
    private static func record(_ value:RefreshAction?) { action=value; updates+=1 }
}
struct DeckIcon: View {
    let symbol:String, label:String
    var selected=false
    let size:CGFloat, action:()->Void
    var body:some View { Button(label,action:action) }
}
// Only artwork is a placeholder. Exercise the actual button and its focus registration.
struct DeckSleeve:View {
    let title:String, portrait:Bool
    var body:some View { Color.clear }
}
struct BCDArtImage<Placeholder:View>:View {
    let urls:[URL], shape:Double
    let placeholder:()->Placeholder
    var body:some View { placeholder() }
}

@MainActor enum Replies {
    static var pending=[CheckedContinuation<DeckShowcase,Error>]()
    static func load(term:String,refresh:Bool) async throws -> DeckShowcase {
        try await withCheckedThrowingContinuation { pending.append($0) }
    }
    static func send(_ ids:[UInt32], soon:[UInt32]=[], index:Int=0, quote:DeckQuote?=nil) {
        let data:[DeckShelf:[UInt32]]=[.hot:ids,.soon:soon]
        let groups=data.mapValues { $0.map { DeckOffer(id:$0,title:"sample",images:[],quote:quote) } }
        pending.remove(at:index).resume(returning:DeckShowcase(groups:groups))
    }
    static func fail() { pending.removeFirst().resume(throwing:URLError(.timedOut)) }
}

@main enum StoreFocus {
    @MainActor static func main() { DeckStore.check() }
}

extension DeckStore {
    static var live:DeckStore!
    static func check() {
        _=NSApplication.shared.setActivationPolicy(.prohibited)
        let nav=DeckNavigation(), store=BCDStore(), f=BCDFocus()
        nav.tab = .store
        f.scope(to:"store.")
        f.deckRoute={ [weak f] id, dir in
            guard let f else {return false}
            return DeckShellRoute.move(dir,from:id,focus:f,nav:nav,store:store)
        }
        let root=VStack {
            Text("Search").bcdFocusable("deck.header.search"){}
            DeckStore(searchRequest:0)
        }.coordinateSpace(name:BCDFocus.space).environmentObject(f).environmentObject(store)
        let host=NSHostingView(rootView:root)
        host.sizingOptions=[]
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:940,height:900),styleMask:.borderless,backing:.buffered,defer:true)
        window.isReleasedWhenClosed=false
        window.contentView=host
        defer {window.close()}

        var failures=0
        func expect(_ ok:Bool,_ reason:String) {
            if !ok { failures+=1; print(reason, "focus:",f.focused ?? "nil") }
        }
        func bound(_ id:String,_ reason:String) {
            expect(f.controllerActive && f.focused==id && f.hasControl(id), reason)
        }
        func step(_ event:()->Void = {}) {
            event()
            for _ in 0..<7 {
                host.needsLayout=true
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.012))
            }
            precondition(!window.isVisible && !window.isKeyWindow)
        }
        step()
        let view=live!
        func submit(_ q:String) { step { view.term=q; view.submit() } }
        func refresh() { step { Task { await view.fetch(view.revision,true) } } }
        func point(_ id:String) { step { f.preview(focused:id) }; bound(id,"Missing initial control "+id) }
        func dismiss() { step { view.web=nil; view.restore() } }

        step { Replies.send([1,2]) }
        expect(!f.hasControl("store.recent"),"Showed history before the first submission")
        guard let pull=PullProbe.action else { print("Missing refresh action"); exit(1) }
        let before=PullProbe.updates
        step { Task { await pull() } }
        expect(view.loading && Replies.pending.count==1,"Pull did not start one refresh")
        expect(PullProbe.updates==before,"Starting a pull updated its refresh environment")
        let beforeMove=PullProbe.updates
        step { f.move(.down) }
        expect(PullProbe.updates==beforeMove,"Controller input updated the refresh environment")
        step { Replies.send([2,3]) }
        expect(!view.loading && view.games.map(\.id)==[2,3],"Pull did not apply its response")
        expect(!f.hasControl("store.game.1"),"Removed card stayed registered after the pull")
        point("store.game.3")
        step { f.press(.a) }
        expect(view.web == .product(3),"Refreshed content retained the old card action")
        dismiss()
        point("store.game.2")
        submit("first")
        step { Task { await pull() } }
        guard Replies.pending.count==1 else { print("Stale pull started a different query"); exit(1) }
        bound("store.search","Lost selection while waiting")
        step { Replies.send([3,4]) }
        step { f.move(.down) }
        bound("store.game.3","Down did not reach the new results")
        point("store.all")
        step { view.term="draft"; f.press(.a) }
        expect(view.web == .search("first"),"The footer submitted an unconfirmed draft")
        step { f.focused=nil }
        dismiss()
        bound("store.all","Did not restore the footer after the cover removed focus")
        point("store.game.4")
        submit("empty")
        step { Replies.send([]) }
        bound("store.search","Lost selection with empty results")
        step { f.move(.down) }
        bound("store.browser","Down did not reach the browser")
        point("store.browser")
        step { f.press(.a) }
        expect(!f.enabled && view.web == .search("empty"),"Wrong web destination or input still enabled")
        dismiss()
        bound("store.browser","Lost browser on return")
        let pending=Task { await view.fetch(view.revision,true) }
        step()
        step { pending.cancel(); Replies.send([42]) }
        expect(view.games.isEmpty,"Cancelled refresh replaced the results")
        expect(!view.loading && f.hasControl("store.browser"),"Cancelled refresh hid the browser indefinitely")
        expect(!f.hasControl("store.retry"),"A confirmed empty response became an interrupted search")

        // Only the newer pull is cancelled. The first request may finish on either side of it.
        func interrupt(_ query:String,oldFirst:Bool) {
            point("store.search")
            submit(query)
            let newer=Task { await view.fetch(view.revision,true) }
            step()
            if oldFirst { step { Replies.send([21,22]) } }
            step { newer.cancel(); Replies.send([23],index:oldFirst ? 0 : 1) }
            if !oldFirst { step { Replies.send([21,22]) } }
        }
        for oldFirst in [true,false] {
            // Start both orders without a result, then repeat each with a confirmed page.
            let query=oldFirst ? "overlap first" : "overlap last"
            interrupt(query,oldFirst:oldFirst)
            expect(!view.loading && !view.failure && view.games.isEmpty,"An obsolete response was published")
            step { f.move(.down) }
            bound("store.retry","Cancellation without a result left no retry action")
            guard f.focused=="store.retry" else {continue}
            step { f.press(.a) }
            bound("store.search","Retry left the selection on a hidden action")
            guard view.loading && Replies.pending.count==1 else {
                expect(false,"Retry did not start exactly one request")
                continue
            }
            step { Replies.send([24,25]) }
            expect(view.games.map(\.id)==[24,25],"Retry did not recover the current search")

            interrupt(query,oldFirst:oldFirst)
            expect(!view.loading && !view.failure && view.games.map(\.id)==[24,25],"Cancelled repeat lost the last page")
            step { f.move(.down) }
            bound("store.game.24","Cancellation left a stale action above the retained cards")
        }
        submit("retry")
        step { Replies.fail() }
        point("store.retry")
        step { f.press(.a) }
        bound("store.search","Retry left focus on a hidden button")
        step { Replies.send([5,6]) }
        point("store.clear")
        step { f.press(.a) }
        step { Replies.send([1,2],soon:[7,8]) }
        bound("store.search","Clearing search did not restore the search field")
        point("store.category.coming_soon")
        step { f.press(.a) }
        point("store.game.8")
        refresh()
        step { Replies.send([1],soon:[7]) }
        bound("store.game.7","Selected offer disappeared on refresh")
        point("store.game.7")
        refresh()
        step { f.press(.a) }
        step { Replies.send([1]) }
        expect(!f.enabled && view.web == .product(7),"Refresh interrupted the open product")
        dismiss()
        bound("store.category.coming_soon","Lost the active shelf on return")
        step { f.move(.down) }
        bound("store.browser","Empty shelf has no reachable action")

        point("store.category.top_sellers")
        step { f.press(.a) }
        point("store.game.1")
        refresh()
        step { f.openLayer("game."); f.preview(focused:"game.title") }
        step { Replies.send([9,10]) }
        expect(f.focused=="game.title","Refresh took focus from the game page")
        step { f.closeLayer("game.") }
        bound("store.game.9","Restored a removed game")
        point("store.game.10")
        step { f.touched() }
        refresh()
        step { Replies.send([9]) }
        expect(!f.controllerActive && f.focused==nil,"Refresh stole touch input")
        step { f.enabled=false; view.present(.store) }
        dismiss()
        expect(!f.enabled && !f.controllerActive,"Web dismissal enabled previously disabled input")
        step { f.enabled=true }

        point("store.game.9")
        f.retainsRow={ $0.hasPrefix("store.game.") }
        submit("old")
        bound("store.search","Kept a recycled row outside the results")
        submit("new")
        step { Replies.send([11],index:1) }
        point("store.game.11")
        step { Replies.send([12]) }
        bound("store.game.11","Late result displaced the current selection")
        refresh()
        refresh()
        step { Replies.send([11,13],index:1) }
        step { Replies.fail() }
        expect(!view.loading && !view.failure && view.games.map(\.id)==[11,13],"Late error replaced a newer refresh")
        bound("store.game.11","Valid selection moved on refresh")
        refresh()
        refresh()
        step { Replies.fail() }
        expect(view.loading && !view.failure,"An older request ended the current refresh")
        step { Replies.send([11]) }
        refresh()
        step { Task { await view.fetch(view.revision,true) }.cancel() }
        step { Replies.send([14]) }
        if !Replies.pending.isEmpty { step { Replies.fail() } }
        expect(!view.loading && view.games.map(\.id)==[14],"Already cancelled task invalidated the active refresh")

        // Switch from a pull to controller input before the reordered results arrive.
        f.retainsRow=nil
        submit("rank")
        let ranked=Array(UInt32(101)...140)
        step { Replies.send(ranked) }
        point("store.search")
        step { f.touched() }
        refresh()
        step { f.move(.down) }
        step { f.move(.down) }
        bound("store.game.101","Could not select the first card during refresh")
        step { Replies.send(Array(ranked.dropFirst())+[101]) }
        for _ in 0..<5 { step() }
        bound("store.game.101","Reordering lost the selected card at the end")
        step { f.move(.left) }
        bound("store.game.140","Left did not follow the new order")
        step { f.move(.right) }
        refresh()
        step { Replies.send(ranked) }
        for _ in 0..<5 { step() }
        bound("store.game.101","Reordering lost the selected card at the start")

        // Both new and retained cards must be visible and actionable after a deep scroll.
        let viewportHeight=host.bounds.height
        func checkProduct(_ id:UInt32) {
            let key="store.game."+String(id)
            bound(key,"Missing card after shrinking to one row")
            let y=f.frame(of:key)?.midY ?? -1
            expect(y>=0 && y<viewportHeight,"Card outside the viewport after shrinking")
            step { f.press(.a) }
            expect(view.web == .product(id),"A did not open the selected product after shrinking")
            dismiss()
        }
        for first:UInt32 in [700,119] {
            submit("shrink")
            step { Replies.send(ranked) }
            point("store.search")
            step { f.touched() }
            refresh()
            step { f.move(.down) }
            step { f.move(.down) }
            for _ in 0..<9 { step { f.move(.down) } }
            bound("store.game.119","Could not reach the tenth row before refresh")
            step { Replies.send([first,701]) }
            for _ in 0..<5 { step() }
            checkProduct(first)
            step { f.move(.right) }
            checkProduct(701)
        }
        // Changing only the price must not unmount a focused card in the lazy grid.
        let ids=Array(UInt32(1)...12)
        submit("prices")
        step { Replies.send(ids) }
        point("store.game.1")
        let end=Int(Date.now.timeIntervalSince1970)+600
        let timed=DeckQuote(currency:"CNY",final:700,was:3500,percentage:80,ends:end,now:0)
        let regular=DeckQuote(currency:"CNY",final:3500,was:nil,now:0)
        for quote in [timed,regular,timed,nil] {
            refresh()
            step { Replies.send(ids,quote:quote) }
            bound("store.game.1","Changing a quote lost focus")
            step { f.press(.a) }
            expect(view.web == .product(1),"Changing a quote left A without a product")
            dismiss()
        }
        let previous = view.recent
        let original = DeckLanguage.preference
        step {
            view.term = "unsent"
            DeckLanguage.select(DeckLanguage.isChinese ? .english : .chinese)
        }
        expect(view.term == "unsent" && view.submitted == "prices", "Language change submitted a draft")
        expect(view.loading && view.matches == nil && Replies.pending.count == 1, "Stale language results")
        let retry = Task { await view.fetch(view.revision, true) }
        step()
        guard Replies.pending.count == 2 else { print("Missing overlapping request"); exit(1) }
        step { retry.cancel(); Replies.send([12], index: 1) }
        step { Replies.send([10]) }
        expect(view.interruptedSearch && f.hasControl("store.retry"), "Lost retry after changing language")
        step { DeckLanguage.select(original) }
        guard Replies.pending.count == 1 else { print("Missing restored-language request"); exit(1) }
        step { Replies.send([11]) }
        expect(view.games.map(\.id) == [11], "Returned to the wrong results")
        expect(view.recent==previous,"Language changes or retries recorded a draft")

        // Only explicit submissions enter this visit's history, including failed searches.
        for q in ["空 白","Alpha","beta"," aLPHa ","slow"] {
            submit(q)
            if q != "slow" { step { Replies.send([31]) } }
            if q==" aLPHa " {
                expect(view.recent==["aLPHa","beta","空 白"],"Duplicate displaced a distinct query")
            }
        }
        expect(view.recent==["slow","aLPHa","beta"],"Wrong order, size or spelling of recent searches")
        point("store.search")
        step { view.term="draft"; f.move(.right) }
        step { f.move(.right) }
        bound("store.recent","Recent searches unreachable from the input")
        step { f.move(.up) }
        bound("deck.header.search","History broke navigation to the header")
        step { f.move(.down) }
        step { f.press(.a) }
        bound("store.recent.0","History did not focus the first choice")
        step { f.move(.down) }
        bound("store.recent.1","Second recent query not reachable")
        expect(view.term=="draft" && Replies.pending.count==1,"Browsing submitted a draft")
        step { f.press(.a) }
        bound("store.search","Running a recent query lost the selection")
        guard Replies.pending.count==2 else { print("Expected exactly one replay"); exit(1) }
        expect(view.term=="aLPHa" && view.submitted=="aLPHa" && view.recent==["aLPHa","slow","beta"],
               "Replay did not promote the selected term")
        step { Replies.send([32],index:1) }
        step { Replies.send([33]) }
        expect(view.games.map(\.id)==[32],"Stale request displaced the replay")
        step { f.touched(); view.toggleRecent() }
        expect(!f.controllerActive && f.hasControl("store.recent.clear"),"Touch opening history took controller focus")
        step { f.activate("store.recent.2") }
        expect(view.submitted=="beta" && !f.controllerActive,"Reordered entry ran the wrong action")
        step { Replies.fail() }
        point("store.retry")
        step { f.press(.a) }
        step { Replies.send([]) }
        expect(view.matches?.isEmpty==true && view.recent==["beta","aLPHa","slow"],"Retry changed history or lost empty results")
        point("store.clear")
        step { f.press(.a) }
        step { Replies.send([34]) }
        step { f.move(.right) }
        bound("store.recent","Clearing the input also cleared recent searches")
        step { f.press(.a) }
        for _ in 0..<4 { step { f.move(.down) } }
        bound("store.category.top_sellers","History blocked the shelves")
        step { f.move(.up) }
        bound("store.recent.clear","Cannot clear recent searches from the shelf")
        step { view.term="unsent"; f.press(.a) }
        bound("store.search","Clearing history did not return to search")
        expect(view.recent.isEmpty && !f.hasControl("store.recent") && !f.hasControl("store.recent.0"),
               "History still present after clearing")
        expect(view.term=="unsent" && view.submitted.isEmpty && view.games.map(\.id)==[34] && Replies.pending.isEmpty,
               "Clearing recent searches changed the draft, page or request")
        submit(" \u{202e} ")
        expect(view.recent.isEmpty && Replies.pending.isEmpty,"Empty cleaned input started a query")
        let long=String(repeating:"词",count:128)
        for draft in ["n","ni","你","e\u{301}","👩🏾‍💻"] {
            step { view.term=draft }
        }
        expect(view.recent.isEmpty && Replies.pending.isEmpty,"Draft edits triggered a search")
        submit(long+"尾")
        submit("  "+long+"另")
        step { f.activate("store.recent") }
        step { f.press(.a) }
        guard Replies.pending.count==1 else { print("Repeated confirmation restarted a pending query"); exit(1) }
        expect(view.recent==[long] && view.submitted==long,"History retained unsubmitted text")
        step { f.activate("store.recent") }
        step { f.activate("store.recent.clear") }
        step { Replies.send([35]) }
        expect(view.recent.isEmpty && view.games.map(\.id)==[35],"Response restored cleared history or lost the result")
        // A completed query can be searched again. An active pull must retain its snapshot.
        submit(long)
        guard Replies.pending.count==1 else { print("Blocked a new search after completion"); exit(1) }
        expect(view.games.map(\.id)==[35],"Repeating the search discarded the last page while loading")
        step { Replies.send([36]) }
        refresh()
        submit(long)
        guard Replies.pending.count==1 else { print("Submission displaced a pull"); exit(1) }
        step { Replies.fail() }
        expect(view.failure && view.games.map(\.id)==[36] && f.hasControl("store.refresh"),"Lost the result or retry on a failed pull")

        // Replaying the current term should recover just like a pull, even with an unsent draft.
        point("store.recent")
        step { f.press(.a) }
        step { f.press(.a) }
        guard Replies.pending.count==1 else { print("Expected a single replay of the current term"); exit(1) }
        step { Replies.fail() }
        expect(view.failure && view.games.map(\.id)==[36],"Failed replay discarded the last page")
        step { f.move(.down) }
        bound("store.refresh","Cannot retry above the retained cards")
        step { f.move(.down) }
        bound("store.game.36","Retry blocked navigation to the retained cards")
        step { f.move(.up) }
        bound("store.refresh","Cannot return to retry from the first card")
        step { view.term="draft"; f.press(.a) }
        guard Replies.pending.count==1 else { print("Expected one retry"); exit(1) }
        expect(view.term=="draft" && view.submitted==long && view.recent==[long],"Retry submitted the draft")
        step { Replies.send([38]) }
        expect(view.games.map(\.id)==[38] && !f.hasControl("store.refresh"),"Retry left stale results or actions")
        submit("timeout")
        expect(view.games.isEmpty && !f.hasControl("store.game.38"),"Old cards survived a different search")
        step { Replies.fail() }
        point("store.retry")
        step { f.press(.a) }
        submit("timeout")
        guard Replies.pending.count==1 else { print("Repeated confirmation restarted retry"); exit(1) }
        step { Replies.send([37]) }
        expect(!view.failure && view.games.map(\.id)==[37],"Lost a successful network retry")
        if failures>0 { exit(1) }
        print("Store controller focus checks passed")
    }
}
