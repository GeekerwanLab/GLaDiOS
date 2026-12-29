// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Run with python3 -B Tests/Runtime/transfer_resume.py <restored source root>.
import Combine
import Foundation

enum BCDStoreFront: String { case steam, gog, epic, ea, amazon, local }
struct Download {
    enum State: Equatable { case queued, active, paused, failed(String) }
    let state: State
}
@MainActor final class Library<ID: Hashable> {
    @Published var downloads = [ID: Download]()
}
@MainActor enum SteamOwnedLibrary {
    static let enabled = true, shared = Library<Int>()
}
@MainActor enum EALibrary {
    static let enabled = true, shared = Library<String>()
}
@MainActor enum AmazonLibrary {
    static let enabled = true, shared = Library<String>()
}
struct BCDContentKey: Hashable {
    let store, id: String
}
struct Driver {
    let store: String
    func key(_ id: String) -> BCDContentKey { .init(store: store, id: id) }
}
enum BCDGOG {
    static let enabled = true, shared = Driver(store: "gog")
}
enum BCDEpic {
    static let enabled = true, shared = Driver(store: "epic")
}
@MainActor final class BCDContentQueue {
    static let shared = BCDContentQueue()
    var jobs = [BCDContentKey: Download]()
    func job(_ key: BCDContentKey) -> Download? { jobs[key] }
}
private struct Question {
    let title, message, confirm: String
    let destructive, defaultCancel: Bool
}
@MainActor private final class Menu {
    var accept: (() -> Void)?
    func confirm(_ question: Question, run: @escaping () -> Void) { accept = run }
}
@MainActor private final class Actions {
    var events = [String]()
    var onResume: (() -> Void)?
    func resumeDownload(_ id: String) { events.append("resume-" + id); onResume?() }
    func pauseDownload(_ id: String) { events.append("pause-" + id) }
    func cancelDownload(_ id: String) { events.append("cancel-" + id) }
}
@MainActor private final class Store {
    var downloads = [BCDDownload]()
    var actions: Actions?
    var windowsRunning = true, windowsStarting = false, windowsClosing = false
    var stopWindows: (() -> Void)?
}

@main @MainActor private struct Row {
    let job: BCDDownload
    let store: Store
    let menu: Menu?
    var visible: (BCDDownload) -> Bool = { _ in true }

    private static func sample(_ source: BCDStoreFront, _ id: String = "1", failed: String? = nil) -> BCDDownload {
        BCDDownload(id: source.rawValue + "." + id, title: "Game", store: source,
                    doneBytes: 50, totalBytes: 100, bytesPerSecond: 0, paused: failed == nil, failed: failed)
    }

    // Keep the visible array unchanged to model a pending, throttled progress update.
    private static func publish(_ store: BCDStoreFront, _ state: Download.State?) {
        let item = state.map(Download.init)
        switch store {
        case .steam: SteamOwnedLibrary.shared.downloads[1] = item
        case .ea: EALibrary.shared.downloads["1"] = item
        case .amazon: AmazonLibrary.shared.downloads["1"] = item
        case .gog, .epic: BCDContentQueue.shared.jobs[.init(store: store.rawValue, id: "1")] = item
        case .local: preconditionFailure()
        }
    }

    private static func checkSummary(english: Bool) {
        let paused = sample(.gog), failed = sample(.epic, failed: "offline")
        var queued = sample(.steam), finishing = sample(.ea), both = sample(.amazon, failed: "")
        queued.paused = false
        queued.totalBytes = 0
        queued.doneBytes = 0
        finishing.paused = false
        finishing.doneBytes = finishing.totalBytes
        both.paused = true
        for jobs in [[], [paused], [failed], [queued, finishing]] {
            precondition(DeckTransferList(jobs).summary == nil)
        }
        precondition(DeckTransferList([paused, queued]).summary == (english ? "1 paused" : "1 项已暂停"))
        precondition(DeckTransferList([queued, failed]).summary == (english ? "1 failed" : "1 项失败"))
        precondition(DeckTransferList([both, failed]).summary == (english ? "2 failed" : "2 项失败"))

        // Keep the IDs unchanged as jobs pause, fail and resume.
        var jobs = [queued, paused, failed, finishing, both]
        precondition(DeckTransferList(jobs).summary == (english ? "2 failed · 1 paused" : "2 项失败 · 1 项已暂停"))
        jobs[4].failed = nil
        precondition(DeckTransferList(jobs).summary == (english ? "1 failed · 2 paused" : "1 项失败 · 2 项已暂停"))
        jobs[2].failed = nil
        precondition(DeckTransferList(jobs).summary == (english ? "2 paused" : "2 项已暂停"))
        jobs[1].paused = false
        jobs[4].paused = false
        precondition(DeckTransferList(jobs).summary == nil)
        for count in 0...2 {
            let jobs = Array(repeating: failed, count: count) + [paused, queued]
            let summary = DeckTransferList(jobs, filter: .failed).summary
            precondition(summary == (english ? "Failed · " : "失败 · ") + String(count))
        }
        let titles = english ? ["All Downloads", "Failed", "Paused", "Active or Queued"]
                             : ["全部下载", "失败", "已暂停", "进行中或排队中"]
        precondition(DeckTransferFilter.allCases.map(\.title) == titles)
        print("PASS download queue summaries and filter titles", english ? "en" : "zh-Hans")
    }

    private static func checkJumps() {
        let pause = sample(.steam), error = sample(.gog, failed: "offline")
        var active = sample(.ea), both = sample(.epic, failed: "")
        active.paused = false
        both.paused = true
        var queued = sample(.ea, "2")
        queued.paused = false
        for jobs in [[], [pause], [error], [active, queued]] {
            precondition(!DeckTransferList(jobs).canJump)
        }
        let list = DeckTransferList([pause, error, active, both])
        precondition(list.next(after: nil) == "downloads.gog.1")
        precondition(list.next(after: "downloads.gog.1") == "downloads.epic.1")
        precondition(list.next(after: "downloads.epic.1") == "downloads.steam.1")
        precondition(list.next(after: "downloads.steam.1") == "downloads.gog.1")
        precondition(DeckTransferList([active, pause]).next(after: nil) == "downloads.steam.1")
        // Look up the last jump by store-qualified ID in the current snapshot.
        precondition(DeckTransferList([both, error, pause]).next(after: "downloads.gog.1") == "downloads.steam.1")
        precondition(DeckTransferList([both, pause]).next(after: "downloads.gog.1") == "downloads.epic.1")
        var recovered = error
        recovered.failed = nil
        precondition(DeckTransferList([active, recovered]).next(after: "downloads.gog.1") == nil)
        // Duplicate IDs cannot be disambiguated by resumeDownload(id) or cancelDownload(id).
        var other = error
        other.store = .amazon
        for copy in [error, other] {
            let duplicates = DeckTransferList([error, copy, pause])
            precondition(Set(duplicates.rows.map(\.id)).count == 3)
            precondition(duplicates.controls == ["downloads.steam.1"])
            precondition(duplicates.next(after: nil) == "downloads.steam.1")
            precondition(!DeckTransferList([error, copy]).canJump)
        }
        precondition(DeckTransferList([]).focusOrder == ["downloads.library"])
        precondition(DeckTransferList([error, error]).focusOrder == ["downloads.storage", "downloads.filter"])
        precondition(list.focusOrder.last == "downloads.attention")
        precondition(DeckTransferList([active, recovered]).focusOrder == ["downloads.ea.1", "downloads.gog.1", "downloads.filter"])
        print("PASS failure-first navigation, wrapping, reorder, disappearance, duplicate IDs")
    }

    private static func checkControlIDs() {
        let plain = sample(.epic, "Sample"), failed = sample(.epic, "Sample.cancel", failed: "offline")
        for jobs in [[plain, failed], [failed, plain]] {
            let list = DeckTransferList(jobs)
            let target = list.next(after: nil)!
            precondition(target != "downloads.epic.Sample.cancel")
            precondition(list.rows.first { $0.id == target }?.job.id == failed.id)
            precondition(DeckTransferFocus.primary(target + ".cancel") == target)
        }
        let names = ["Sample", "Sample.cancel", "Sample.cancel.cancel", "Sample.attention", "attention"]
        let jobs = names.map { sample(.epic, $0) }
        precondition(jobs.allSatisfy { BCDEpicRules.claimedApp($0.id, enabled: true) != nil })
        let keys = DeckTransferList(jobs).controls
        precondition(keys[0] == "downloads.epic.Sample" && keys[3] == "downloads.epic.Sample.attention")
        let page = ["downloads.attention", "downloads.storage", "downloads.library", "downloads.filter", "downloads.clear"]
        let all = keys + keys.map { $0 + ".cancel" } + page + ["filter", "clear"].map(DeckTransferFocus.row)
        precondition(Set(all).count == all.count)
        precondition(DeckTransferFocus.row("row.epic.Sample.cancel.main") != keys[1])
        print("PASS Epic job IDs, row actions and page controls stay distinct")
    }

    // The controller registers an action on appearance. Invoke that original
    // action after a refresh without recreating the row or changing its ID.
    private static func checkFirstPress() {
        let store = Store(), actions = Actions(), menu = Menu()
        store.actions = actions
        store.windowsRunning = false
        var active = sample(.steam)
        active.paused = false
        let paused = sample(.steam), failed = sample(.steam, failed: "offline")
        func press(_ original: BCDDownload, _ rows: [BCDDownload], _ state: Download.State?,
                   _ expected: [String]) {
            store.downloads = [original]
            let activate = Row(job: original, store: store, menu: menu).toggle
            store.downloads = rows
            publish(.steam, state)
            actions.events = []
            activate()
            precondition(menu.accept == nil && actions.events == expected)
        }
        let resume = ["resume-steam.1"], pause = ["pause-steam.1"]
        press(active, [active], .active, pause)
        press(active, [failed], .failed("offline"), resume)
        press(paused, [failed], .failed("offline"), resume)
        press(failed, [paused], .paused, resume)
        press(failed, [active], .active, pause)
        press(active, [sample(.gog), paused], .paused, resume)
        press(active, [], nil, [])
        press(active, [failed, failed], .failed("offline"), [])
        press(active, [failed], .active, [])
        var other = paused
        other.store = .ea
        press(active, [other], .paused, [])
        print("PASS registered primary action uses current state at first press")
    }

    private static func checkFilters() {
        let paused = sample(.steam), failed = sample(.gog, failed: "offline")
        var waiting = sample(.epic), finishing = sample(.ea), both = sample(.amazon, failed: "")
        waiting.paused = false
        waiting.totalBytes = 0
        finishing.paused = false
        finishing.doneBytes = finishing.totalBytes
        both.paused = true
        let jobs = [paused, waiting, failed, finishing, both]
        for (filter, expected) in [(DeckTransferFilter.all, jobs), (.failed, [failed, both]),
                                   (.paused, [paused]), (.active, [waiting, finishing])] {
            let list = DeckTransferList(jobs, filter: filter)
            precondition(list.rows.map(\.job) == expected && list.showsFilter)
            precondition(list.canJump == (filter == .all))
            if filter != .all { precondition(list.focusOrder.first == DeckTransferFocus.clear) }
        }
        let none = DeckTransferList([waiting], filter: .paused)
        precondition(none.rows.isEmpty && none.showsFilter && none.focusOrder.first == DeckTransferFocus.clear)
        let empty = DeckTransferList([], filter: .paused)
        precondition(empty.filter == .all && !empty.showsFilter && empty.focusOrder == [DeckTransferFocus.library])
        precondition(!DeckTransferList([paused]).showsFilter)
        // The other copy is hidden, but a command would still reach it by ID.
        let duplicate = DeckTransferList([paused, sample(.steam, failed: "offline")], filter: .paused)
        precondition(duplicate.rows.count == 1 && duplicate.rows[0].ambiguous && duplicate.controls.isEmpty)
        let large = (0..<1001).map { i in
            var job = jobs[i % jobs.count]
            job.id += ".\(i)"
            return job
        }
        precondition(DeckTransferList(large, filter: .failed).rows.map(\.job) == large.filter { $0.failed != nil })
        precondition(DeckTransferList(large.reversed(), filter: .paused).rows.count == 201)
        precondition(DeckTransferList(large, filter: .active).rows.count == 400)
        print("PASS filtered queue, ordered rows, empty recovery, duplicate IDs and 1001 jobs")

        let store = Store(), menu = Menu(), actions = Actions()
        store.actions = actions
        store.downloads = [paused, failed]
        publish(.steam, .paused)
        var scope = DeckTransferFilter.paused
        let row = Row(job: paused, store: store, menu: menu, visible: { scope.includes($0) })
        for press in [row.toggle, row.ask] {
            scope = .failed
            press()
            precondition(menu.accept == nil)
            scope = .paused
            press()
            precondition(menu.accept != nil)
            scope = .failed
            menu.accept?()
            menu.accept = nil
            scope = .paused
            press()
            precondition(menu.accept != nil)
            store.downloads[0].paused = false
            menu.accept?()
            menu.accept = nil
            press()
            precondition(menu.accept == nil && actions.events.isEmpty)
            store.downloads[0] = paused
        }
        print("PASS hidden row, hidden confirmation and state changes")
    }

    static func main() {
        checkFilters()
        checkJumps()
        checkControlIDs()
        checkFirstPress()
        let english = CommandLine.arguments[1] == "en"
        checkSummary(english: english)
        if CommandLine.arguments[2] == "switch" {
            DeckLanguage.select(english ? .chinese : .english)
            checkSummary(english: !english)
            _ = UserDefaults.standard.synchronize()
        } else {
            DeckLanguage.select(.system)
            checkSummary(english: !english)
        }
        let paused = sample(.steam), failed = sample(.steam, failed: "first")
        let resumed = ["resume-steam.1", "stop"]
        var failures = 0, cases = 0
        func check(_ name: String, _ job: BCDDownload, _ expected: [String] = [],
                   registered: BCDDownload? = nil, change: (Store) -> Void) {
            cases += 1
            publish(job.store, job.failed.map(Download.State.failed) ?? .paused)
            let store = Store(), menu = Menu(), actions = Actions()
            store.downloads = [job]
            store.actions = actions
            store.stopWindows = { actions.events.append("stop") }
            Row(job: registered ?? job, store: store, menu: menu).toggle()
            precondition(menu.accept != nil && actions.events.isEmpty, name)
            change(store)
            menu.accept?()
            menu.accept = nil
            if actions.events != expected {
                print("FAIL", name, actions.events, "expected", expected)
                failures += 1
            }
        }
        check("reordered", paused, resumed) { $0.downloads.insert(sample(.steam, "2"), at: 0) }
        check("retry", failed, resumed) { _ in }
        check("failed after registration", failed, resumed, registered: paused) { _ in }
        check("back to registration state after prompt", failed, registered: paused) { store in
            store.downloads = [paused]
            publish(.steam, .paused)
        }
        check("duplicate after confirmation", paused) { $0.downloads.append(paused) }
        check("changed source", paused) { $0.downloads[0].store = .gog }
        check("removed", paused) { $0.downloads = [] }
        check("replaced", paused) { $0.downloads = [sample(.steam, "2")] }
        check("active", paused) { $0.downloads[0].paused = false }
        check("error changed", failed) { $0.downloads[0].failed = "second" }
        check("error cleared", failed) { $0.downloads[0].failed = nil }
        check("closing", paused) { $0.windowsClosing = true }
        check("starting", paused) { $0.windowsStarting = true }
        check("starting while stopped", paused) { $0.windowsStarting = true; $0.windowsRunning = false }
        check("missing actions", paused) { $0.actions = nil }
        check("closed", paused, ["resume-steam.1"]) { $0.windowsRunning = false }
        check("started during resume", paused, ["resume-steam.1"]) { store in
            store.windowsRunning = false
            store.actions?.onResume = { [weak store] in store?.windowsRunning = true }
        }
        check("closing during resume", paused, ["resume-steam.1"]) { store in
            store.actions?.onResume = { [weak store] in store?.windowsClosing = true }
        }
        for source in [BCDStoreFront.steam, .ea, .amazon, .gog, .epic] {
            let job = sample(source), retry = sample(source, failed: "first")
            let accepted = ["resume-" + job.id, "stop"]
            let name = source.rawValue
            check(name + " still paused", job, accepted) { _ in }
            check(name + " same failure", retry, accepted) { _ in }
            check(name + " removed", job) { _ in publish(source, nil) }
            check(name + " active", job) { _ in publish(source, .active) }
            check(name + " queued", job) { _ in publish(source, .queued) }
            check(name + " new failure", job) { _ in publish(source, .failed("first")) }
            check(name + " failure changed", retry) { _ in publish(source, .failed("second")) }
            check(name + " paused after failure", retry) { _ in publish(source, .paused) }
        }

        // A controller action can outlive its snapshot. The menu also runs the
        // accepted action after closing, when the queue may have changed again.
        func stop(_ name: String, _ job: BCDDownload, present: Bool = true, cancel: Bool = false,
                  change: (Store) -> Void) {
            cases += 1
            let store = Store(), menu = Menu(), actions = Actions()
            store.actions = actions
            store.downloads = [job]
            publish(job.store, present ? (job.paused ? .paused : .active) : nil)
            Row(job: job, store: store, menu: menu).ask()
            let confirmed = menu.accept
            menu.accept = nil
            change(store)
            confirmed?()
            if (confirmed != nil) != present || actions.events != (cancel ? ["cancel-" + job.id] : []) {
                print("FAIL stop", name, actions.events)
                failures += 1
            }
        }
        var active = paused
        active.paused = false
        active.bytesPerSecond = 20
        stop("finished before controller press", active, present: false) { _ in publish(.steam, .active) }
        stop("finished before menu closed", active) { _ in publish(.steam, nil) }
        stop("same ID requeued", active) { _ in
            publish(.steam, nil)
            publish(.steam, .queued)
            publish(.steam, .active)
        }
        stop("replaced row", active) { $0.downloads = [sample(.steam, "2")] }
        stop("duplicate after confirmation", active) { $0.downloads.append(active) }
        stop("changed store", active) { $0.downloads[0].store = .ea }
        stop("progress and reordering", active, cancel: true) { store in
            store.downloads[0].doneBytes += 20
            store.downloads[0].bytesPerSecond = 0
            store.downloads.insert(sample(.steam, "2"), at: 0)
            SteamOwnedLibrary.shared.downloads[2] = .init(state: .queued)
            SteamOwnedLibrary.shared.downloads[2] = nil
        }
        stop("same task changes state", paused, cancel: true) { store in
            publish(.steam, .active)
            publish(.steam, .paused)
            publish(.steam, .failed("offline"))
            store.downloads[0] = sample(.steam, failed: "offline")
        }
        for source in [BCDStoreFront.ea, .amazon, .gog, .epic] {
            stop(source.rawValue, sample(source), cancel: true) { _ in }
        }
        for decline in [false, true] {
            let store = Store(), actions = Actions()
            store.actions = actions
            store.downloads = [active]
            publish(.steam, .active)
            var menu: Menu? = Menu()
            weak var released: Menu?
            released = menu
            Row(job: active, store: store, menu: menu).ask()
            precondition(menu?.accept != nil)
            if decline { menu?.accept = nil }
            menu = nil
            cases += 1
            if released != nil || !actions.events.isEmpty {
                print("FAIL stop menu retained or acted after dismissal", decline)
                failures += 1
            }
        }
        if failures > 0 { exit(1) }
        print("PASS transfer resume and stop confirmations (\(cases) checks)")
    }
}
