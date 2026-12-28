// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// Keep first run, the library and the session menu on the same locale.
/// Leave the root identity alone so switching never resets a download or form.
struct DeckInterfaceLocale: ViewModifier {
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .environment(\.locale, DeckLanguage.current.locale)
            .onChange(of: phase) { _, next in
                if next == .active { DeckLanguage.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                DeckLanguage.refresh()
            }
    }
}

private extension DeckLanguage.Preference {
    var label: String {
        switch self {
        case .system: deckText("跟随系统", "System")
        case .chinese: "简体中文"
        case .english: "English"
        }
    }
}

/// Show language names in their own scripts so a mistaken choice is reversible.
struct DeckLanguagePicker: View {
    static let focusID = "settings.directory.language"
    private typealias Choice = DeckLanguage.Preference
    private var title: String { deckText("语言", "Language") }

    static func step(_ delta: Int) {
        let choices = Choice.allCases
        guard let index = choices.firstIndex(of: DeckLanguage.preference) else { return }
        DeckLanguage.select(choices[(index + delta + choices.count) % choices.count])
    }

    var body: some View {
        let current = DeckLanguage.preference
        Menu {
            Picker(selection: Binding(get: { DeckLanguage.preference }, set: { DeckLanguage.select($0) })) {
                ForEach(Choice.allCases, id: \.self) { choice in
                    Text(verbatim: choice == .system ? deckText("跟随系统", "Follow System") : choice.label)
                        .tag(choice)
                }
            } label: { Text(verbatim: title) }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe").imageScale(.large)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Text(verbatim: title).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        Text(verbatim: current.label).font(.subheadline)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: title).font(.subheadline.weight(.semibold))
                        Text(verbatim: current.label).font(.caption)
                    }
                    // The first-run mark and the Settings column leave less
                    // space than the entire screen, even in landscape.
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .foregroundStyle(BCDStyle.text)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .frame(minHeight: 44)
            .background(BCDStyle.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(Self.focusID)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: current.label))
    }
}
