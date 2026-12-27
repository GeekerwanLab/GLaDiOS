// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Build the host fixture with the actual row actions, without SwiftUI:
// { cat Tests/Runtime/TransferResume.swift; echo 'extension Row {'
//   sed -n '/^    private var command:/p; /^    private func ask()/,$p' App/Views/DeckTransfers.swift
// } > "$TMPDIR/TransferResume.swift"
private struct Job {
    let id: String
    var title: String { id }
    var paused = true
    var failed: String?
}
private struct BCDDownloadButton {
    let paused, failed: Bool
    var resumes: Bool { paused || failed }
}
private struct Question {
    let title, message, confirm: String
    let destructive, defaultCancel: Bool
}
private final class Menu {
    var accept: (() -> Void)?
    func confirm(_ question: Question, run: @escaping () -> Void) { accept = run }
}
private final class Actions {
    var events = [String]()
    var onResume: (() -> Void)?
    func resumeDownload(_ id: String) { events.append("resume-" + id); onResume?() }
    func pauseDownload(_ id: String) { events.append("pause-" + id) }
    func cancelDownload(_ id: String) { events.append("cancel-" + id) }
}
private final class Store {
    var downloads = [Job]()
    var actions: Actions?
    var windowsRunning = true, windowsStarting = false, windowsClosing = false
    var stopWindows: (() -> Void)?
}

@main private struct Row {
    let job: Job
    let store: Store
    let menu: Menu?

    static func main() {
        let paused = Job(id: "A"), failed = Job(id: "A", paused: false, failed: "first")
        let resumed = ["resume-A", "stop"]
        var failures = 0
        func check(_ name: String, _ job: Job, _ expected: [String] = [], change: (Store) -> Void) {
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
        check("reordered", paused, resumed) { $0.downloads.insert(Job(id: "B"), at: 0) }
        check("retry", failed, resumed) { _ in }
        check("removed", paused) { $0.downloads = [] }
        check("replaced", paused) { $0.downloads = [Job(id: "B")] }
        check("active", paused) { $0.downloads[0].paused = false }
        check("error changed", failed) { $0.downloads[0].failed = "second" }
        check("error cleared", failed) { $0.downloads[0].failed = nil }
        check("closing", paused) { $0.windowsClosing = true }
        check("starting", paused) { $0.windowsStarting = true }
        check("starting while stopped", paused) { $0.windowsStarting = true; $0.windowsRunning = false }
        check("missing actions", paused) { $0.actions = nil }
        check("closed", paused, ["resume-A"]) { $0.windowsRunning = false }
        check("started during resume", paused, ["resume-A"]) { store in
            store.windowsRunning = false
            store.actions?.onResume = { [weak store] in store?.windowsRunning = true }
        }
        check("closing during resume", paused, ["resume-A"]) { store in
            store.actions?.onResume = { [weak store] in store?.windowsClosing = true }
        }
        if failures > 0 { exit(1) }
        print("PASS transfer resume confirmation")
    }
}
