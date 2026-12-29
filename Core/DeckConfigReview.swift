// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Inspect just the open draft. Keep line numbers, never keys or values.
struct DeckConfigReview {
    struct Lines: Equatable {
        let first: Int
        var last: Int
    }

    let keyCount: Int
    let repeated: [Lines]
    private(set) var index = 0

    var hasNext: Bool { index + 1 < repeated.count }

    func next() -> Self? {
        guard hasNext else { return nil }
        var page = self
        page.index += 1
        return page
    }

    init(_ draft: String) {
        // Match the per-game key syntax. Count blank lines and notes for navigation.
        let text = draft.hasPrefix("\u{FEFF}") ? draft.dropFirst() : draft[...]
        let rows = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        var keys: [String: Lines] = [:]
        for (index, row) in rows.enumerated() {
            guard let equals = row.firstIndex(of: "=") else { continue }
            let key = row[..<equals].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.hasPrefix("#") else { continue }
            let line = index + 1
            keys[key, default: Lines(first: line, last: line)].last = line
        }
        keyCount = keys.count
        repeated = keys.values.filter { $0.first != $0.last }.sorted { $0.first < $1.first }
    }

    func summary(in language: DeckLanguage = .current) -> String {
        guard keyCount > 0 else {
            return deckText("草稿中没有设置行。", "No settings in this draft.", in: language)
        }
        if keyCount == 1 && repeated.isEmpty {
            return deckText("草稿中只有一项设置。", "This draft has just one setting.", in: language)
        }
        guard !repeated.isEmpty else {
            return deckText("已检查草稿中的 \(keyCount) 项设置，未发现重复键。",
                            "Checked \(keyCount) settings in this draft. No repeated keys.", in: language)
        }
        let lines = repeated[index]
        return deckText("重复键 \(index + 1)/\(repeated.count) · 首次出现在第 \(lines.first) 行，草稿中以第 \(lines.last) 行为准。",
                        "Repeated key \(index + 1) of \(repeated.count). First set on line \(lines.first). In this draft, line \(lines.last) takes precedence.", in: language)
    }
}
