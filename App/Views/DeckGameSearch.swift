// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// Held only while a result is open. Returning restores the query and row,
/// while closing the sheet discards both.
struct DeckGameSearchReturn {
    let origin: BCDGameOptionsPage
    let resultID: String
    let target: BCDGameOptionsPage
    let targetID: String?
}

struct DeckGameSearch: View {
    static let fieldID = "game.panel.lookup"
    static var title: String { deckText("搜索游戏选项", "Search Game Options") }
    static var hint: String { deckText("搜索", "Search") }

    let menu: DeckGameOptions
    @ObservedObject var model: BCDGamePageModel
    let origin: BCDGameOptionsPage
    let show: (BCDGameOptionsPage, String?) -> Void
    let compact: Bool
    let close: () -> Void
    @EnvironmentObject private var focus: BCDFocus
    @FocusState private var editing: Bool
    // Rotating between the bottom sheet and the side panel recreates this
    // view. Keep the current text on the game page until the search closes.
    private var query: String { model.deckSearchQuery }

    private func navigationButton(_ symbol: String, id: String, label: String,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .bold))
                .frame(width: 44, height: 44)
                .background(BCDStyle.surfaceRaised, in: Circle())
        }
        .buttonStyle(.plain)
        .bcdFocusable(id, cornerRadius: 22, action: action)
        .accessibilityLabel(label).accessibilityIdentifier(id)
    }

    private func field(first: String?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(BCDStyle.textSoft).accessibilityHidden(true)
            TextField(Self.title, text: $model.deckSearchQuery, prompt: Text(compact ? Self.hint : Self.title))
                .autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search)
                .focused($editing)
                .onSubmit {
                    editing = false
                    focus.focused = first ?? Self.fieldID
                }
                .accessibilityIdentifier(Self.fieldID)
            if !query.isEmpty {
                Button { model.deckSearchQuery = ""; editing = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(deckText("清除搜索", "Clear Search"))
            }
        }
        .padding(.leading, 12).frame(minHeight: 44)
        .background(BCDStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 12))
        .bcdFocusable(Self.fieldID, cornerRadius: 12) { editing = true }
    }

    var body: some View {
        let sections = menu.matches(query, in: model.details, game: model.game) { target, id, result in
            editing = false
            model.deckSearchReturn = DeckGameSearchReturn(origin: origin, resultID: result, target: target, targetID: id)
            show(target, id)
        }
        VStack(alignment: .leading, spacing: compact ? 4 : 8) {
            // On a landscape phone the keyboard and suggestions can leave
            // less than 170 points. Keep the first result above both.
            HStack(spacing: 6) {
                if compact, let back = origin.back(model) {
                    navigationButton("chevron.left", id: "game.panel.back", label: deckText("返回上一级", "Back")) {
                        show(back.page, back.focus)
                    }
                }
                field(first: sections.first?.rows.first?.focusID)
                if compact {
                    navigationButton("xmark", id: "game.panel.close",
                                     label: deckText("关闭游戏选项", "Close Game Options"), action: close)
                }
            }
            .padding(.horizontal, compact ? 10 : 18)
            .padding(.top, compact ? 6 : 0)
            if sections.isEmpty {
                Text(DeckMenuSearch(query).isEmpty
                     ? deckText("输入名称或缩写，查找这款游戏可用的选项。", "Enter a name or abbreviation to find options for this game.")
                     : deckText("未找到匹配的选项。请尝试更短的关键词。", "No matching options. Try a shorter search."))
                    .font(.subheadline).foregroundStyle(BCDStyle.textSoft)
                    .padding(.horizontal, 22).padding(.top, 8)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            DeckGameDirectory(sections: sections)
                        }
                        .padding(.horizontal, 18).padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onAppear {
                        if let id = focus.focused, id.hasPrefix("game.panel.row.find.") {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: focus.focused) { _, id in
                        if let id, id.hasPrefix("game.panel.row.find.") {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: query) { _, _ in
                        if let first = sections.first?.rows.first { proxy.scrollTo(first.focusID, anchor: .top) }
                    }
                }
            }
        }
        .onAppear {
            #if IDECK_PREVIEW
            if query.isEmpty { model.deckSearchQuery = UserDefaults.standard.string(forKey: "DeckGameQuery") ?? "" }
            #endif
            // Keep typing through a rotation. Returning from a result or
            // dismissing the keyboard intentionally leaves the results visible.
            editing = model.deckSearchEditing ?? query.isEmpty
        }
        .onChange(of: editing) { _, active in
            model.deckSearchEditing = active
            if active { focus.focused = Self.fieldID }
        }
        .onChange(of: focus.focused) { _, id in if id != Self.fieldID { editing = false } }
    }
}

struct DeckGameSearchButton: View {
    let tab: DeckGameTab
    let show: (BCDGameOptionsPage, String?) -> Void
    @EnvironmentObject private var focus: BCDFocus

    var body: some View {
        Button {
            show(.search(tab, focus.focused), nil)
        } label: {
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(BCDStyle.surfaceRaised, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(DeckGameSearch.title)
        .accessibilityIdentifier("game.panel.searchButton")
    }
}
