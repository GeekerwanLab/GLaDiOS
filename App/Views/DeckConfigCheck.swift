// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

struct DeckConfigCheck: View {
    // The controller keeps its first action. Read the current draft on demand.
    @Binding var draft: String
    @State private var report: DeckConfigReview?
    @EnvironmentObject private var focus: BCDFocus
    @State private var owner = UUID()
    @State private var returnTo = "game.panel.save"
    private let checkID = "game.panel.config.check"

    private var title: String {
        guard let report else { return deckText("检查重复键", "Check for Repeated Keys") }
        return report.hasNext ? deckText("下一个重复键", "Next Repeated Key")
                              : deckText("收起检查结果", "Close Report")
    }

    var body: some View {
        Button(action: check) {
            VStack(alignment: .leading, spacing: 6) {
                if let report {
                    Text(verbatim: report.summary())
                        .font(BCDStyle.body(14)).foregroundStyle(BCDStyle.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Label(title, systemImage: "doc.text.magnifyingglass")
                    .font(BCDStyle.label(15)).foregroundStyle(BCDStyle.lavender)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(BCDStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: report?.summary() ?? ""))
        .accessibilityIdentifier(checkID)
        .bcdFocusable(checkID, cornerRadius: 12, action: check)
        .onAppear { focus.setNavigator(BCDGamePage.panelLayer, owner: owner, move: move) }
        .onDisappear { focus.removeNavigator(BCDGamePage.panelLayer, owner: owner) }
        .onChange(of: draft) { report = nil }
    }

    // The full-width row can be outside both buttons’ directional cones on iPad.
    // Return to the button the player came from, even after the report changes height.
    private func move(_ direction: BCDMove) -> Bool {
        guard focus.ownsLayer(BCDGamePage.panelLayer), let id = focus.focused else { return false }
        if direction == .down, id == "game.panel.save" || id == "game.panel.cancel",
           focus.hasControl(checkID) {
            returnTo = id
            focus.focused = checkID
        } else if direction == .up, id == checkID, focus.hasControl(returnTo) {
            focus.focused = returnTo
        } else { return false }
        return true
    }

    private func check() {
        if let report { self.report = report.next() }
        else { report = DeckConfigReview(draft) }
    }
}
