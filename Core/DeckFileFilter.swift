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
    private let matches: @Sendable (String, String) -> Bool

    init(matches: @escaping @Sendable (String, String) -> Bool = { $0.localizedCaseInsensitiveContains($1) }) {
        self.matches = matches
    }

    func replace(_ next: Snapshot) {
        let moved = snapshot.path != next.path
        snapshot = next
        ordered = nil
        if moved && !query.isEmpty { query = "" }
        else { update() }
    }

    private func update() {
        let items = snapshot.items
        if order == .name { ordered = items }
        else if ordered == nil && items.count <= 128 { ordered = items.sorted(by: order.precedes) }
        if let ordered, query.isEmpty {
            rows = ordered
        } else if let ordered, ordered.count <= 128 {
            rows = ordered.filter { matches($0.name, query) }
        } else {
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
        let worker = Task.detached(priority: .userInitiated) { [items = snapshot.items, ordered, order, query, matches] in
            let sorted = try ordered ?? items.sorted { a, b in
                try Task.checkCancellation()
                return order.precedes(a, b)
            }
            let rows = try query.isEmpty ? sorted : sorted.filter { item in
                try Task.checkCancellation()
                return matches(item.name, query)
            }
            return (sorted, rows)
        }
        let result = try? await withTaskCancellationHandler(operation: { try await worker.value },
                                                           onCancel: { worker.cancel() })
        guard let result, !Task.isCancelled, requestID == id else { return }
        (ordered, rows) = result
        requestID = nil
    }
}
