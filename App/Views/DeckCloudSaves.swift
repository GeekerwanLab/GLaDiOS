// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// The same transfer readout appears under Play and while a launch waits for saves.
struct DeckCloudSaves: View {
    let status: DeckCloudStatus

    private var tint: Color {
        switch status.state {
        case .failed: DeckInk.danger
        case .differ, .waiting: DeckInk.warning
        case .synced(let count) where count > 0: DeckInk.success
        default: DeckInk.active
        }
    }

    var body: some View {
        HStack(spacing: 11) {
            if status.working && status.fraction == nil {
                ProgressView().tint(tint).frame(width: 24)
            } else {
                Image(systemName: status.symbol).font(.title3).foregroundStyle(tint).frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        title.fixedSize()
                        Spacer(minLength: 0)
                        detail.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        title
                        detail
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if let fraction = status.fraction {
                    ProgressView(value: fraction).tint(tint)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: status.title))
        .accessibilityValue(Text(verbatim: status.detail))
    }

    private var title: some View {
        Text(verbatim: status.title).font(.subheadline.bold()).foregroundStyle(DeckInk.shell)
    }

    private var detail: some View {
        Text(verbatim: status.detail).font(.subheadline.weight(.medium).monospacedDigit())
            .foregroundStyle(tint)
    }
}

/// Shown above the library when the game's page has closed for Play.
struct DeckCloudLaunchNote: View {
    let game: String
    let status: DeckCloudStatus
    var cancel: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: game).font(.headline).lineLimit(2).foregroundStyle(DeckInk.shell)
            DeckCloudSaves(status: status)
            if status.working {
                Text(deckText("同步完成后将自动启动游戏", "The game will start when sync finishes."))
                    .font(.footnote).foregroundStyle(DeckInk.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let cancel {
                Button(deckText("取消启动", "Cancel launch"), action: cancel)
                    .font(.subheadline.bold()).foregroundStyle(DeckInk.active)
                    .frame(minHeight: 44)
                    .accessibilityHint(deckText("仅取消启动，云存档会继续同步", "Cloud sync will continue."))
            }
        }
        .padding(16)
        .frame(maxWidth: 480, alignment: .leading)
        .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(DeckInk.line))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
        .padding(.horizontal, 16)
        .accessibilityElement(children: cancel == nil ? .combine : .contain)
        .accessibilityIdentifier("launch.cloud")
        .allowsHitTesting(cancel != nil)
    }
}
