// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// The standalone tuning report and app labels share the same clock. Keep the
/// device's hour cycle independent of the language used for day periods.
struct DeckDateLabels {
    let language: Locale.Language
    let region: String?
    private let cycle: Locale.HourCycle
    private let padHour: Bool
    private let implicitChineseMY: Bool

    static let simplifiedChinese = Locale(identifier: "zh-Hans")

    // Resolve on each refresh or export so in-app language changes take effect.
    static func interface(fallback: Locale = .current) -> Self {
        let tag = deckText(simplifiedChinese.identifier, "en")
        return Self(locale: tag.isEmpty ? fallback : Locale(identifier: tag))
    }

    init(locale: Locale) {
        language = locale.language
        region = locale.region?.identifier ?? Locale.Language(identifier: language.maximalIdentifier).region?.identifier
        cycle = locale.hourCycle
        // zh-MY uses d/M/y and H:mm. Explicit zh-Hans-MY and zh-Hant-MY use y/M/d and HH:mm.
        implicitChineseMY = region == "MY" && locale.language.languageCode == "zh" &&
            Locale.Components(identifier: locale.identifier).languageComponents.script == nil
        switch language.languageCode {
        case "zh":
            padHour = language.script == "Hant" || region == "SG" || region == "MO" ||
                (region == "MY" && !implicitChineseMY)
        case "en": padHour = Locale(identifier: language.maximalIdentifier).hourCycle == .oneToTwelve
        default: padHour = true
        }
    }

    // Match BCDFormat.civil's range before its fallback loses the distinction
    // between a corrupt timestamp and a genuine date at the Unix epoch.
    static func canDisplay(_ date: Date) -> Bool {
        let stamp = date.timeIntervalSince1970
        return stamp.isFinite && abs(stamp) < 1e13
    }

    func tune(_ date: Date, seconds: Bool) -> String {
        guard Self.canDisplay(date) else { return "—" }
        let c = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        guard let y = c.year, let m = c.month, let d = c.day,
              let h = c.hour, let minute = c.minute, let s = c.second else { return "—" }
        let separator = language.languageCode == "en" ? ", " : language.script == "Hant" ? "\u{2009}" : " "
        return numericDate(y, m, d) + separator + clock(h, minute, second: seconds ? s : nil)
    }

    private func numericDate(_ y: Int, _ m: Int, _ d: Int) -> String {
        // The app language can be Simplified Chinese in a US or UK region.
        // Use an unambiguous year-first fallback outside the known patterns.
        switch region {
        case "US", "PH": return "\(m)/\(d)/\(y)"
        case "GB", "FR", "BR", "001",
             "MY" where language.languageCode == "en", "ID" where language.languageCode == "en":
            return "\(two(d))/\(two(m))/\(y)"
        case "HK", "AU", "IN", "IE", "ES",
             "MY" where implicitChineseMY, "ID" where language.languageCode == "zh",
             "MO" where language.script == "Hant":
            return "\(d)/\(m)/\(y)"
        case "NZ": return "\(d)/\(two(m))/\(y)"
        case "DE", "AT", "CH": return "\(d).\(m).\(y)"
        case "CN": return "\(y)/\(m)/\(d)"
        case "SG", "MO":
            if language.script == "Hans" { return "\(y)年\(m)月\(d)日" }
            return "\(two(d))/\(two(m))/\(y)"
        case "JP" where language.languageCode == "en", "ZA": return "\(y)/\(two(m))/\(two(d))"
        case "JP", "TW", "MY", "EG": return "\(y)/\(m)/\(d)"
        default: return "\(y)-\(two(m))-\(two(d))"
        }
    }

    func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    func clock(_ hour: Int, _ minute: Int, second: Int? = nil, completion: Bool = false) -> String {
        let separator = region == "ID" && language.languageCode == "en" ? "." : ":"
        let tail = separator + two(minute) + (second.map { separator + two($0) } ?? "")
        guard cycle == .oneToTwelve || cycle == .zeroToEleven else {
            let h = hour == 0 && cycle == .oneToTwentyFour ? 24 : hour
            return (completion || padHour ? two(h) : String(h)) + tail
        }
        let h = cycle == .oneToTwelve && hour % 12 == 0 ? 12 : hour % 12
        let time = String(h) + tail
        if language.languageCode == "zh" {
            if region == "HK" { return (hour < 12 ? "上午" : "下午") + time }
            switch hour {
            case 0..<5: return "凌晨" + time
            case 5..<8: return (language.script == "Hant" && region != "MO" ? "清晨" : "早上") + time
            case 8..<12: return "上午" + time
            case 12: return "中午" + time
            case 13..<19: return "下午" + time
            default: return "晚上" + time
            }
        }
        let period = hour < 12 ? "AM" : "PM"
        return time + "\u{202F}" + (region == "GB" || region == "AU" ? period.lowercased() : period)
    }
}

// The bilingual app's concrete deckText wins over this generic overload.
// Standalone builds have no app locale override.
private func deckText<Tag: StringProtocol>(_ chinese: Tag, _ english: Tag) -> String { "" }
