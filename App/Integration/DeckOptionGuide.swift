// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Per-page copy. The app never reads this resource during launch or gameplay.
/// Only mutate the label fields of temporary views. All writes still use the
/// original option, key, enum value and default from the compatibility engine.
final class DeckOptionGuide {
    struct Catalog: Decodable {
        let groups: [String:String]
        let labels: [String:String]
        let rows: [String:[String]]
    }
    private lazy var catalog: Catalog? = {
        guard let url = Bundle.main.url(forResource:"DeckOptions",withExtension:"plist"),
              let data = try? Data(contentsOf:url,options:.mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(Catalog.self,from:data)
    }()
    private var index: [String:Data] = [:]

    private static let scalarReview = "FEX 标量运算（跨基本块） · 实验"

    private func scalarReviewNote(for entry: BCDConfigEntry) -> String? {
        guard entry.key == "env.GLADIOS_FEX_SCALAR", entry.title == Self.scalarReview, catalog != nil else { return nil }
        return "研究构建沿用原有标量开关。跨基本块检查高位，可能增加首次转译耗时。仅在 AFP 关闭时使用。重启 GLaDiOS 后生效。"
    }

    static func translationEntries(profile: String?) -> [BCDConfigEntry] {
        guard let profile, let choice = DeckFEXOptions.profiles[profile] else { return [] }
        let research = profile.hasPrefix("research-")
        return DeckFEXOptions.rows.compactMap { row in
            guard row.group == .common || row.group == choice.group else { return nil }
            let title = research && row.key == .scalar ? scalarReview : row.title
            return BCDConfigEntry(key: "env." + row.key.name, title: title, kind: .toggle,
                                  defaultValue: choice.fallback, category: "x86 emulation (FEX)", note: row.note, choices: [])
        }
    }

    private static let translation = translationEntries(
        profile: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String)

    /// Use the same presence test as the row badge. An explicit empty value
    /// or a value equal to the default still counts as an override.
    func entries(_ catalog: [BCDConfigEntry], matching term: Data,
                 overrides: [String: String]? = nil) -> [BCDConfigEntry] {
        func included(_ entry: BCDConfigEntry) -> Bool {
            if let overrides, overrides[entry.key] == nil { return false }
            return matches(entry, term: term)
        }
        let original = term.isEmpty && overrides == nil ? catalog : catalog.filter(included)
        guard !Self.translation.isEmpty else { return original }
        return original + Self.translation.filter(included)
    }

    static var overridesTitle: String { deckText("仅看已设置", "Show Overrides Only") }
    static func overridesState(_ enabled: Bool) -> String {
        enabled ? deckText("开启", "On") : deckText("关闭", "Off")
    }
    static var overridesEmpty: String { deckText("本页暂无已设置的选项。", "No overrides on this page.") }
    static var overridesUnmatched: String {
        deckText("没有匹配的已设置选项。试试关闭筛选。", "No matching overrides. Try turning off the filter.")
    }

    /// Normalize both sides before matching UTF-8. Build the needle only once per
    /// query, and retain the index no longer than the settings page itself.
    static func searchKey(_ text: String) -> Data {
        Data(text.lowercased().precomposedStringWithCanonicalMapping.utf8)
    }

    func category(_ name: String) -> String {
        catalog?.groups[name] ?? name
    }
    func display(_ original: BCDConfigEntry, technical: Bool) -> BCDConfigEntry {
        guard let catalog else { return original }
        var item = original
        if let row = catalog.rows[item.key], row.count == 2 {
            item.title = row[0]
            item.note = technical && !original.note.isEmpty ? original.note : row[1]
        }
        if let note = scalarReviewNote(for: original) {
            item.title = original.title
            if !technical { item.note = note }
        }
        item.choices = item.choices.map {
            BCDSettingsChoice(value:$0.value,label:catalog.labels[$0.label] ?? $0.label)
        }
        return item
    }

    func matches(_ entry: BCDConfigEntry, term: Data) -> Bool {
        guard !term.isEmpty else { return true }
        if let saved = index[entry.key] { return saved.range(of:term) != nil }
        var labels = catalog?.rows[entry.key] ?? []
        if let note = scalarReviewNote(for: entry) { labels.append(note) }
        let alias = BCDSettingsText.key(entry.key)
        let values = [entry.key,alias,entry.title,entry.note,entry.category,category(entry.category)] + labels
        let combined = Self.searchKey(values.joined(separator:"\n"))
        index[entry.key] = combined
        return combined.range(of:term) != nil
    }
}

// The standalone catalog uses Chinese. Bilingual builds use the concrete
// deckText overload, which observes the app's current language.
private func deckText<Text: StringProtocol>(_ chinese: Text, _ english: Text) -> String {
    String(chinese)
}
