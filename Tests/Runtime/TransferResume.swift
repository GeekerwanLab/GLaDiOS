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
            precondition(jobs.queueSummary == nil)
        }
        precondition([paused, queued].queueSummary == (english ? "1 paused" : "1 项已暂停"))
        precondition([queued, failed].queueSummary == (english ? "1 failed" : "1 项失败"))
        precondition([both, failed].queueSummary == (english ? "2 failed" : "2 项失败"))

        // Keep the IDs unchanged as jobs pause, fail and resume.
        var jobs = [queued, paused, failed, finishing, both]
        precondition(jobs.queueSummary == (english ? "2 failed · 1 paused" : "2 项失败 · 1 项已暂停"))
        jobs[4].failed = nil
        precondition(jobs.queueSummary == (english ? "1 failed · 2 paused" : "1 项失败 · 2 项已暂停"))
        jobs[2].failed = nil
        precondition(jobs.queueSummary == (english ? "2 paused" : "2 项已暂停"))
        jobs[1].paused = false
        jobs[4].paused = false
        precondition(jobs.queueSummary == nil)
        print("PASS download queue summaries", english ? "en" : "zh-Hans")
    }

    static func main() {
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
        func check(_ name: String, _ job: BCDDownload, _ expected: [String] = [], change: (Store) -> Void) {
            cases += 1
            publish(job.store, job.failed.map(Download.State.failed) ?? .paused)
            let store = Store(), menu = Menu(), actions = Actions()
            store.downloads = [job]
            store.actions = actions
            store.stopWindows = { actions.events.append("stop") }
            Row(job: job, store: store, menu: menu).toggle()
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
