// SPDX-License-Identifier: GPL-3.0-only
// Local Chinese edition, 2026-12-17. Read-only, bundle-local translations.
// On iOS the first view also starts the independent launch assistant.
import Foundation

enum ChineseInterface {
    private struct Phrase: Decodable {
        let parts: [String]
        let words: [String]
        let numbers: [Bool]
        func render(_ source: String, _ dictionary: [String: String]) -> String? {
            guard let start = parts.first, let end = parts.last,
                  source.hasPrefix(start), source.hasSuffix(end),
                  source.utf8.count >= start.utf8.count + end.utf8.count else { return nil }
            var rest = source.dropFirst(start.count).dropLast(end.count)
            var out = words[0]
            for i in 1..<parts.count {
                let arg: Substring
                if i == parts.count - 1 { arg = rest }
                else {
                    guard let split = rest.range(of: parts[i], options: .literal) else { return nil }
                    arg = rest[..<split.lowerBound]
                    rest = rest[split.upperBound...]
                }
                if numbers[i - 1] && (arg.isEmpty || !arg.allSatisfy({ $0.isNumber || ".,-".contains($0) })) { return nil }
                let original = String(arg)
                out += dictionary[original] ?? ChineseInterface.localTime(original) ?? original
                out += words[i]
            }
            return out
        }
    }
    private struct DataSet: Decodable {
        let exact: [String: String]
        let phrases: [String: [Phrase]]
    }
    private static let data: DataSet? = {
        guard Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true,
              let url = Bundle.main.url(forResource: "BCDDisplay", withExtension: "plist"),
              let file = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(DataSet.self, from: file)
    }()
    static func display(_ value: String) -> String {
        #if os(iOS) && !targetEnvironment(simulator)
        let missed = Launcher.start
        if value == "Black Myth: Wukong" || value == "黑神话：悟空" {
            return EarlySpace.title(value, zh: data != nil, state: WukongCheck.current, missed: missed)
        }
        #endif
        guard !value.isEmpty, value.utf8.count <= 6000, let d = data else { return value }
        if let match = d.exact[value] { return match }
        guard value.utf8.count < 1800 else { return value }
        if value.contains(" · ") || value.contains(" • ") || value.contains(" › ") || value.contains(" | ") {
            for divider in ["  ·  ", " · ", "  •  ", " • ", "   |   ", " › "] where value.contains(divider) {
                let pieces = value.components(separatedBy: divider)
                guard pieces.count <= 8 else { continue }
                let parts = pieces.map { translatePart($0, d) }
                // Try pieces before a broad sentence pattern such as “Played …”.
                if parts != pieces { return parts.joined(separator: divider) }
            }
        }
        return translatePart(value, d)
    }
    private static func translatePart(_ value: String, _ d: DataSet) -> String {
        if let word = d.exact[value] { return word }
        guard let first = value.utf8.first, let last = value.utf8.last else { return value }
        if let time = localTime(value) { return time }
        for id in ["p" + String(first), "s" + String(last), "m"] {
            guard let phrases = d.phrases[id] else { continue }
            for phrase in phrases {
                if let word = phrase.render(value, d.exact) { return word }
            }
        }
        return value
    }
    private static let months = ["Jan":1,"Feb":2,"Mar":3,"Apr":4,"May":5,"Jun":6,
                                  "Jul":7,"Aug":8,"Sep":9,"Oct":10,"Nov":11,"Dec":12]
    private static func localTime(_ value: String) -> String? {
        guard let c = value.utf8.first, (48...57).contains(c), value.utf8.count < 40 else { return nil }
        let words = value.split(separator: " ")
        guard words.count >= 2 else { return nil }
        if words.count == 2, Double(words[0]) != nil {
            if words[1] == "h" { return String(words[0]) + " 小时" }
            if words[1] == "min" { return String(words[0]) + " 分钟" }
        }
        guard let day = Int(words[0]), (1...31).contains(day), let month = months[String(words[1])] else { return nil }
        let md = String(month) + "月" + String(day) + "日"
        if words.count == 2 { return md }
        guard words[2].count == 4, Int(words[2]) != nil else { return nil }
        let ymd = String(words[2]) + "年" + md
        if words.count == 3 { return ymd }
        if words.count == 5, words[3] == "at", words[4].count == 5, words[4].contains(":") {
            return ymd + " " + words[4]
        }
        return nil
    }
}
