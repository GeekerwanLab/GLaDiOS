// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.

// Appended to the standalone config reader. Keep its normal LF parser
// unchanged. Wine also accepts the other Foundation newline characters.
extension MadeiraConfig {
    struct FEXOverrides {
        private(set) var settings: [(key: String, value: String, bytes: Range<Int>)] = []
        private var legacy: [Range<Int>] = []
        private var mixed = false
        private var adjacent = false

        init(_ data: Data, keys: Set<String>, editing: String? = nil) {
            guard !keys.isEmpty || editing != nil else { return }
            let start = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            for line in data[start...].split(separator: 10, omittingEmptySubsequences: false) {
                // Wine falls back to Latin-1 per LF line, then splits that
                // text on Foundation newlines. Preserve original byte offsets.
                let utf8 = String(data: line, encoding: .utf8)
                guard let text = utf8 ?? String(data: line, encoding: .isoLatin1) else { continue }
                let scalars = text.unicodeScalars
                let segments = scalars.split(omittingEmptySubsequences: false, whereSeparator: CharacterSet.newlines.contains)
                let ordinary = segments.count == 1 || (segments.count == 2 && scalars.last == "\r")
                let previous = settings.count
                var containsFEX = false
                var offset = line.startIndex
                for raw in segments {
                    let body = String(raw)
                    let end = offset + (utf8 == nil ? raw.count : body.utf8.count)
                    defer {
                        offset = end
                        if raw.endIndex < scalars.endIndex {
                            offset += utf8 == nil ? 1 : scalars[raw.endIndex].utf8.count
                        }
                    }
                    let field = body.trimmingCharacters(in: .whitespaces)
                    guard !field.hasPrefix("#"), let eq = field.firstIndex(of: "=") else { continue }
                    var name = field[..<eq].trimmingCharacters(in: .whitespaces)
                    if name.hasPrefix("env.") {
                        name = "env." + name.dropFirst(4).trimmingCharacters(in: .whitespaces)
                        if !ordinary && name.uppercased().hasPrefix("ENV.GLADIOS_FEX_") { containsFEX = true }
                    }
                    guard name == editing || (name.hasPrefix("env.") &&
                        keys.contains("env." + name.dropFirst(4).uppercased())) else { continue }
                    let value = field[field.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    let next = line.endIndex + (line.endIndex < data.endIndex ? 1 : 0)
                    settings.append((name, value, offset..<(ordinary ? next : end)))
                    if !ordinary && utf8 == nil { legacy.append(line.startIndex..<line.endIndex) }
                }
                if containsFEX {
                    mixed = true
                    if previous != settings.count { adjacent = true }
                }
            }
        }

        // Never export unrelated lines from a profile that was skipped.
        var launch: String? {
            settings.isEmpty ? nil : settings.map { $0.key + " = " + $0.value }.joined(separator: "\n")
        }

        var finalValues: [String: String] {
            var values = [String: String]()
            for item in settings { values[item.key] = item.value }
            return values
        }

        // Use the same repair before measuring a tuning layer and when a
        // saved profile wins over that layer. An empty value is not absence.
        func repairing(_ text: String) -> String? {
            guard !settings.isEmpty else { return nil }
            let keys = Set(settings.map { "env." + $0.key.dropFirst(4).uppercased() })
            let values = FEXOverrides(Data(text.utf8), keys: keys).finalValues
            var seen = Set<String>()
            let missing = settings.reversed().compactMap { item -> String? in
                guard seen.insert(item.key).inserted, values[item.key] != item.value else { return nil }
                return item.key + " = " + item.value
            }
            guard !missing.isEmpty else { return nil }
            let prefix = text.isEmpty || text.utf8.last == 10 ? text : text + "\n"
            return prefix + missing.reversed().joined(separator: "\n") + "\n"
        }

        func removing(_ keys: Set<String>, from data: Data) throws -> Data {
            let edits = settings.filter { keys.contains($0.key) }.map(\.bytes)
            // Both lists are in file order. Visit each edit once even when
            // a legacy file repeats the same key on many lines.
            var result = Data()
            var offset = data.startIndex
            var index = edits.startIndex
            func copy(until end: Int) {
                while index < edits.endIndex, edits[index].lowerBound < end {
                    let edit = edits[index]
                    result.append(data[offset..<edit.lowerBound])
                    offset = edit.upperBound
                    index += 1
                }
                result.append(data[offset..<end])
                offset = end
            }
            // Removing an invalid byte can make the rest decode differently,
            // even turning an old comment into additional environment lines.
            for line in legacy where line.lowerBound >= offset {
                copy(until: line.lowerBound)
                let start = result.endIndex
                copy(until: line.upperBound)
                let rest = result[start...]
                if rest.contains(where: { $0 >= 128 }), String(data: rest, encoding: .utf8) != nil {
                    throw CocoaError(.fileWriteInapplicableStringEncoding)
                }
            }
            copy(until: data.endIndex)
            return result
        }

        // A different setting on the same LF line must not erase a user's
        // explicit off value. Leave ordinary, unrelated edits to the old writer.
        static func edit(_ data: Data, key: String, value: String?, keys: Set<String> = [],
                         game: Bool = false) throws -> Data? {
            guard keys.contains(key) || data.range(of: Data("env.".utf8)) != nil else { return nil }
            let view = FEXOverrides(data, keys: [], editing: key)
            guard keys.contains(key) || view.adjacent || (game && view.mixed) else { return nil }
            var updated = try view.removing([key], from: data)
            if let value {
                if !updated.isEmpty && updated.last != 10 && updated != Data([0xef, 0xbb, 0xbf]) { updated.append(10) }
                updated.append(contentsOf: "\(key) = \(value)\n".utf8)
            }
            return updated
        }
    }

    static func launchText(_ text: String?, fexKeys: Set<String>) -> String? {
        guard !fexKeys.isEmpty, let text, parse(text).isEmpty else { return text }
        return FEXOverrides(Data(text.utf8), keys: fexKeys).launch
    }

    static func applyGame(_ text: String?, fexKeys: Set<String>, onFailure: () -> Void,
                          skippedProfile: () -> String?) throws -> [String: String] {
        let entry = launchText(text, fexKeys: fexKeys)
        // Preserve the saved game settings even if an earlier tuning layer
        // omitted the line or still contains an old value. Never edit that file.
        if !fexKeys.isEmpty, let profile = skippedProfile() {
            let saved = FEXOverrides(Data(profile.utf8), keys: fexKeys)
            guard !saved.settings.isEmpty else { return try applyGame(entry, onFailure: onFailure) }
            if getenv("MADEIRA_CFG_GAME") != nil {
                return try applyGame(entry ?? "", savedFEX: saved, onFailure: onFailure)
            }
            return try applyGame([entry, saved.launch].compactMap { $0 }.joined(separator: "\n"), onFailure: onFailure)
        }
        return try applyGame(entry, onFailure: onFailure)
    }
}
