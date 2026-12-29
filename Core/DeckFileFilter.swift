// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Observation

@MainActor @Observable final class DeckFileFilter {
    enum Order: CaseIterable, Sendable {
        case name, newest, largest

        // The directory reader already put folders first and naturally sorted
        // names. A stable sort keeps that order for folders and tied files.
        func precedes(_ a: DeckFileItem, _ b: DeckFileItem) -> Bool {
            if a.folder != b.folder { return a.folder }
            switch self {
            case .name: return false
            case .newest: return (a.stamp.seconds, a.stamp.nanos) > (b.stamp.seconds, b.stamp.nanos)
            case .largest: return a.stamp.size > b.stamp.size
            }
        }
    }

    /// Built by the directory reader, including the one pass for patch availability.
    struct Snapshot: Sendable {
        let path: DeckFilePath
        let items: [DeckFileItem]
        let hasPatch: Bool

        init(_ items: [DeckFileItem], at path: DeckFilePath = .root) {
            self.path = path
            self.items = items
            hasPatch = items.contains(where: \.patch)
        }

        // The patch picker only offers originals. Check extensions once on the directory reader.
        init(originalsIn root: DeckFileRoot, at path: DeckFilePath) throws {
            self.path = path
            items = try root.list(path).items.filter { item in
                try Task.checkCancellation()
                return !item.patch
            }
            hasPatch = false
        }
    }

    private(set) var snapshot = Snapshot([])
    private(set) var rows: [DeckFileItem] = []
    private(set) var requestID: UUID?
    var query = "" { didSet { if query != oldValue { update() } } }
    var order: Order = .name { didSet { if order != oldValue { ordered = nil; update() } } }
    // Reuse the chosen order across keystrokes. Name order shares snapshot storage.
    @ObservationIgnored private var ordered: [DeckFileItem]?
    @ObservationIgnored private var active: Task<([DeckFileItem], [DeckFileItem]), Error>?
    // Cache only completed searches in this snapshot. A longer
    // localized query need not be a subset of the previous query's matches.
    private struct SearchResult {
        let query: String
        let locale: Locale
        let order: Order
        let rows: [DeckFileItem]
    }
    @ObservationIgnored private var recent: [SearchResult] = []
    private let matches: @Sendable (String, String) -> Bool

    init(matches: @escaping @Sendable (String, String) -> Bool = { $0.localizedCaseInsensitiveContains($1) }) {
        self.matches = matches
    }

    func replace(_ next: Snapshot) {
        let moved = snapshot.path != next.path
        snapshot = next
        ordered = nil
        recent.removeAll()
        if moved && !query.isEmpty { query = "" }
        else { update() }
    }

    private func update() {
        // A new request invalidates the previous worker before SwiftUI replaces its task.
        active?.cancel()
        active = nil
        let items = snapshot.items
        if order == .name { ordered = items }
        else if ordered == nil && items.count <= 128 { ordered = items.sorted(by: order.precedes) }
        if let ordered, query.isEmpty {
            rows = ordered
        } else if let ordered, ordered.count <= 128, ordered.isEmpty || query.utf8.count <= 255 {
            rows = ordered.filter { matches($0.name, query) }
        } else {
            // Long combining sequences can be slow even for one row. Never truncate the query.
            // Never offer actions on a previous result while matching a new snapshot.
            rows = []
            requestID = UUID()
            return
        }
        requestID = nil
    }

    /// The panel's task owns the lifetime of this search, including cancellation on dismissal.
    func search() async {
        guard let id = requestID, !Task.isCancelled else { return }
        let query = self.query
        let locale = Locale.current
        let hit = recent.firstIndex { $0.query.utf8.elementsEqual(query.utf8) && $0.locale == locale }
        if let hit, recent[hit].order == order, ordered != nil {
            let result = recent.remove(at: hit)
            recent.append(result)
            rows = result.rows
            requestID = nil
            return
        }
        let previous = hit.map { recent[$0] }
        active?.cancel()
        let worker = Task.detached(priority: .userInitiated) { [items = snapshot.items, ordered, order, query, matches] in
            try Task.checkCancellation()
            let sorted = try ordered ?? items.sorted { a, b in
                try Task.checkCancellation()
                return order.precedes(a, b)
            }
            if query.isEmpty { return (sorted, sorted) }
            if let previous, previous.order == order { return (sorted, previous.rows) }
            // Matching only uses a name. Iterate in the snapshot's stable tie order.
            let names = previous.map { Set($0.rows.lazy.map(\.name)) }
            let rows = try sorted.filter { item in
                try Task.checkCancellation()
                return names?.contains(item.name) ?? matches(item.name, query)
            }
            return (sorted, rows)
        }
        active = worker
        let result = try? await withTaskCancellationHandler(operation: { try await worker.value },
                                                           onCancel: { worker.cancel() })
        guard active == worker else { return }
        active = nil
        guard let result, !Task.isCancelled, requestID == id else { return }
        (ordered, rows) = result
        // Keep several narrow searches, with a shared row budget even in very large folders.
        if !query.isEmpty, query.utf8.count <= 8_192, rows.count <= 1_024 {
            if let hit { recent.remove(at: hit) }
            recent.append(SearchResult(query: query, locale: locale, order: order, rows: rows))
            while recent.count > 8 || recent.reduce(0, { $0 + $1.rows.count }) > 2_048 {
                recent.removeFirst()
            }
        }
        requestID = nil
    }
}
