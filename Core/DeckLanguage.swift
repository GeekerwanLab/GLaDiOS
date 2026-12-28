// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Observation
import os

/// Presentation only. Never use this preference for a game's language, a
/// download depot, an account region, a filename or a stored identifier.
enum DeckLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case chinese = "zh-Hans"

    enum Preference: String, CaseIterable, Sendable {
        case system
        case chinese = "zh-Hans"
        case english = "en"

        init(stored: String?) {
            self = stored.flatMap(Self.init(rawValue:)) ?? .system
        }

        func resolve(_ preferredLanguages: [String]) -> DeckLanguage {
            switch self {
            case .english: return .english
            case .chinese: return .chinese
            case .system:
                // Prefer the user's first language, independent of region.
                // All Chinese scripts use the available Simplified Chinese UI.
                let tag = preferredLanguages.first ?? ""
                let language = tag.prefix { $0 != "-" && $0 != "_" }.lowercased()
                return language == "zh" ? .chinese : .english
            }
        }

        static let key = "GLaDiOS.interfaceLanguage"
        static func read(from defaults: UserDefaults = .standard) -> Self {
            Self(stored: defaults.string(forKey: key))
        }
        func save(to defaults: UserDefaults = .standard) {
            if self == .system {
                defaults.removeObject(forKey: Self.key)
            } else {
                defaults.set(rawValue, forKey: Self.key)
            }
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }
    var storeCode: String { self == .chinese ? "schinese" : "english" }
    var acceptLanguage: String { self == .chinese ? "zh-CN,zh;q=0.9,en;q=0.5" : "en-US,en;q=0.9" }

    /// Join complete sentences without adding spaces to Chinese prose.
    static func sentences(_ fragments: String...) -> String {
        fragments.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: isChinese ? "" : " ")
    }

    static var current: Self { settings.value.language }
    static var isChinese: Bool { current == .chinese }
    static var preference: Preference { settings.value.preference }

    @MainActor static func select(_ preference: Preference) {
        preference.save()
        refresh()
    }

    /// The launch framework and the app have independent Swift modules.
    /// Invalidate both synchronously, before the next SwiftUI transaction.
    @MainActor static func refresh() {
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static let changed = Notification.Name("GLaDiOS.interfaceLanguageChanged")
    private static let settings = Settings()

    private struct Value: Equatable, Sendable {
        let preference: Preference
        let language: DeckLanguage

        init() {
            preference = .read()
            language = preference.resolve(Locale.preferredLanguages)
        }
    }

    // SwiftUI tracks reads even in nested view builders. Worker threads
    // producing errors and notifications can read the same small snapshot.
    private final class Settings: Observable, Sendable {
        private let observation = ObservationRegistrar()
        private let snapshot = OSAllocatedUnfairLock(initialState: Value())

        init() {
            // One process-lifetime observer per module.
            _ = NotificationCenter.default.addObserver(forName: changed, object: nil, queue: nil) { [weak self] _ in
                self?.reload()
            }
        }

        var value: Value {
            observation.access(self, keyPath: \.value)
            return snapshot.withLock { $0 }
        }

        private func reload() {
            let next = Value()
            guard snapshot.withLock({ $0 != next }) else { return }
            observation.withMutation(of: self, keyPath: \.value) {
                snapshot.withLock { $0 = next }
            }
        }
    }
}

/// Keep interpolated data out of translation lookups. Only the selected
/// expression runs, including when it contains a formatter or a file name.
@inline(__always)
func deckText(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String,
              in language: DeckLanguage = .current) -> String {
    language == .chinese ? chinese() : english()
}
