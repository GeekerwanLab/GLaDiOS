// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Use the actual log reader, backed only by synthetic entries.
@MainActor private final class LogStore {
    static let shared = LogStore()
    struct Entry {
        enum Level { case info, error }
        var lastTimestamp: Int
        var lastRaw: String
        var level: Level
    }
    var rows = [Entry]()
    var reads = 0
    var entries: [Entry] { reads += 1; return rows }
}

@main @MainActor enum MacMenuLog {
    static func main() {
        let store = LogStore.shared
        var page = DeckMacLogPage()
        var other = DeckMacLogPage()
        // Empty is a legitimate paused snapshot. SwiftUI reads before onAppear.
        precondition(page.lines().isEmpty)
        page.show("log")
        page.pause(true)
        store.rows = (0..<200).reversed().map {
            .init(lastTimestamp: $0, lastRaw: " line \($0)\n", level: $0 == 80 ? .error : .info)
        }
        precondition(page.lines().isEmpty && !page.needsRefresh)
        page.pause(false)
        let first = page.lines()
        precondition(page.needsRefresh && first.count == 120)
        precondition(first.first == BCDLogLine(id: 0, text: "line 80", error: true))
        precondition(first.last?.text == "line 199")
        // A repeated signature changes its text and position before the tap.
        store.rows[119].lastTimestamp = 200
        store.rows[119].lastRaw = "updated"
        let reads = store.reads
        page.pause(true)
        page.show("log")
        for _ in 0..<120 { precondition(page.lines() == first && !page.needsRefresh) }
        precondition(store.reads == reads)
        other.show("log")
        precondition(other.lines().last?.text == "updated")
        other.pause(true)
        store.rows = (201...320).map { .init(lastTimestamp: $0, lastRaw: "\($0)", level: .info) }
        precondition(DeckMacLogPage.current().suffix(20).map(\.text) == (301...320).map(String.init))
        precondition(page.lines() == first)
        page.pause(false)
        precondition(page.lines().map(\.text) == (201...320).map(String.init))
        precondition(other.lines().last?.text == "updated")
        for next in ["help", nil] {
            other.show(next)
            other.pause(true) // a late toggle after leaving the page
            precondition(!other.needsRefresh && !other.paused)
            other.show("log")
            precondition(other.needsRefresh && other.lines() == page.lines())
            other.pause(true)
        }
        print("PASS Mac log pause, latest 120, no paused reads, live strip, window and page isolation")
    }
}
