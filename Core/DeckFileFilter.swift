// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Observation

@MainActor @Observable final class DeckFileFilter {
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
    }

    private(set) var snapshot = Snapshot([])
    private(set) var rows: [DeckFileItem] = []
    private(set) var requestID: UUID?
    var query = "" { didSet { if query != oldValue { update() } } }
    private let matches: @Sendable (String, String) -> Bool

    init(matches: @escaping @Sendable (String, String) -> Bool = { $0.localizedCaseInsensitiveContains($1) }) {
        self.matches = matches
    }

    func replace(_ next: Snapshot) {
        let moved = snapshot.path != next.path
        snapshot = next
        if moved && !query.isEmpty { query = "" }
        else { update() }
    }

    private func update() {
        let items = snapshot.items
        if query.isEmpty {
            rows = items
        } else if items.count <= 128 {
            rows = items.filter { matches($0.name, query) }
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
        let worker = Task.detached(priority: .userInitiated) { [items = snapshot.items, query, matches] in
            try items.filter { item in
                try Task.checkCancellation()
                return matches(item.name, query)
            }
        }
        let result = try? await withTaskCancellationHandler(operation: { try await worker.value },
                                                           onCancel: { worker.cancel() })
        guard let result, !Task.isCancelled, requestID == id else { return }
        rows = result
        requestID = nil
    }
}
