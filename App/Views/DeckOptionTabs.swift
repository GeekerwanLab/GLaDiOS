// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

extension EnvironmentValues {
    /// The row a touch search navigated to, independent of controller focus.
    @Entry var deckSearchTarget: String? = nil
}

protocol DeckOptionTab: RawRepresentable, Hashable where RawValue == String {
    var title: String { get }
    var shortTitle: String { get }
}

extension DeckGameTab: DeckOptionTab {
    var title: String {
        switch self {
        case .recommended: deckText("推荐", "Recommended")
        case .settings: deckText("设置", "Settings")
        case .manage: deckText("管理", "Manage")
        }
    }

    var shortTitle: String {
        self == .recommended ? deckText("推荐", "Quick Picks") : title
    }
}

/// The same strip on the game sheet and in the Settings sidebar. The full
/// label remains available to VoiceOver on compact phones.
struct DeckOptionTabs<Tab: DeckOptionTab>: View {
    let tabs: [Tab]
    let selected: Tab
    let prefix: String
    let select: (Tab) -> Void

    var body: some View {
        if tabs.count > 1 {
            HStack(spacing: 3) {
                ForEach(tabs, id: \.self) { tab in
                    let active = tab == selected
                    Button { if !active { select(tab) } } label: {
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: tab.title).fixedSize()
                            Text(verbatim: tab.shortTitle).lineLimit(1).minimumScaleFactor(0.72)
                        }
                        .font(.subheadline.weight(active ? .bold : .medium))
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .foregroundStyle(active ? DeckInk.onAccent : BCDStyle.textSoft)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(DeckInk.active)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DeckPress())
                    .accessibilityLabel(Text(verbatim: tab.title))
                    .accessibilityInputLabels(tab.shortTitle == tab.title
                        ? [Text(verbatim: tab.title)]
                        : [Text(verbatim: tab.title), Text(verbatim: tab.shortTitle)])
                    .accessibilityIdentifier(prefix + tab.rawValue)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(3)
            .background(BCDStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }
}

/// The registered controller target survives same-ID refreshes. Bind its
/// action to this mounted row so a disappearing owner cannot replace a newer
/// one. A callback can change even when the label and enabled state do not.
struct DeckGameRowFocus: ViewModifier {
    let row: BCDGameRow
    let cornerRadius: CGFloat
    private let revision = UUID()
    @State private var controllerAction: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .bcdFocusable(row.focusID, cornerRadius: cornerRadius) { controllerAction?() }
            .onChange(of: revision, initial: true) {
                controllerAction = row.enabled && !row.still ? row.run : nil
            }
    }
}

/// Compact summaries on the three tabs. Existing engine editors still own
/// the choices, longer notes and confirmations after opening a row.
struct DeckGameDirectory: View {
    let sections: [BCDGameSection]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ForEach(sections, id: \.rows.first?.id) { section in
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: section.title)
                    .font(.subheadline.bold()).foregroundStyle(BCDStyle.textSoft)
                    .padding(.leading, 5).accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(section.rows) { row in
                        if row.id != section.rows.first?.id {
                            Rectangle().fill(BCDStyle.stroke).frame(height: 1).padding(.leading, 12)
                        }
                        button(row)
                    }
                }
                .background(BCDStyle.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(BCDStyle.stroke).allowsHitTesting(false))
            }
            .padding(.top, 6)
        }
    }

    private func button(_ row: BCDGameRow) -> some View {
        Button(action: row.run) {
            HStack(spacing: 10) {
                if let symbol = row.symbol, !type.isAccessibilitySize {
                    Image(systemName: symbol).font(.body.weight(.medium))
                        .foregroundStyle(row.tone == .destructive ? BCDStyle.alert : BCDStyle.lavender)
                        .frame(width: 23).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if let value = row.value, !value.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                title(row).fixedSize()
                                Spacer(minLength: 0)
                                summary(value, row).fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                title(row)
                                summary(value, row)
                            }
                        }
                    } else {
                        title(row)
                    }
                    if let detail = row.detail, !detail.isEmpty {
                        Text(detail).font(.footnote)
                            .foregroundStyle(row.tone == .warning ? BCDGameColors.amber : BCDStyle.textSoft)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let on = row.toggle {
                    BCDGameSwitch(on: on)
                } else if row.chevron {
                    Image(systemName: "chevron.right").font(.caption.bold())
                        .foregroundStyle(BCDStyle.textSoft).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .disabled(!row.enabled).opacity(row.enabled ? 1 : 0.65)
        .modifier(DeckGameRowFocus(row: row, cornerRadius: 12))
        .id(row.focusID).accessibilityIdentifier(row.focusID)
    }

    private func title(_ row: BCDGameRow) -> some View {
        HStack(spacing: 6) {
            Text(row.title).font(.callout.weight(.semibold))
                .foregroundStyle(row.tone == .destructive ? BCDStyle.alert : BCDStyle.text)
            if row.changed {
                Circle().fill(BCDStyle.lavender).frame(width: 6, height: 6)
                    .accessibilityLabel(deckText("已修改", "Modified"))
            }
        }
    }

    private func summary(_ value: String, _ row: BCDGameRow) -> some View {
        Text(value).font(.subheadline)
            .foregroundStyle(row.tone == .warning ? BCDGameColors.amber : BCDStyle.textSoft)
    }
}

extension Array where Element: DeckOptionTab {
    func nextTab(from tab: Element, by delta: Int) -> Element? {
        guard count > 1, let index = firstIndex(of: tab) else { return nil }
        return self[(index + count + delta % count) % count]
    }
}

extension BCDGameOptionsPage {
    func editor(for id: String) -> Self {
        self == .group(DeckGameShortcut.upscaling.id) ? .quickChoice(id) : .setting(id)
    }

    var choiceID: String? {
        switch self {
        case .setting(let id), .quickChoice(let id): id
        default: nil
        }
    }
}

extension DeckGameMenu {
    func tabHints(from requested: DeckGameTab, select: @escaping (DeckGameTab) -> Void) -> [(BCDHint, () -> Void)] {
        let current = visibleTab(requested)
        guard let previous = tabs.nextTab(from: current, by: -1),
              let next = tabs.nextTab(from: current, by: 1) else { return [] }
        return [
            (BCDHint(button: .leftShoulder, title: deckText("上一页", "Prev")), { select(previous) }),
            (BCDHint(button: .rightShoulder, title: deckText("下一页", "Next")), { select(next) })
        ]
    }
}
