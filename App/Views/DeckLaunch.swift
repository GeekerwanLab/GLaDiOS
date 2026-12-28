// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// Reserve the bright part of a landscape for the artwork. In portrait the
/// controls sit across the full width and need a stronger vertical fade.
struct DeckLaunchShading: ViewModifier {
    let wide: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        content
            .overlay(LinearGradient(stops: [
                .init(color: DeckInk.base.opacity(0.05), location: 0),
                .init(color: DeckInk.base.opacity(0.12), location: wide ? 0.47 : 0.28),
                .init(color: DeckInk.base.opacity(0.90), location: wide ? 0.94 : 0.67),
                .init(color: DeckInk.base, location: 1)
            ], startPoint: .top, endPoint: .bottom))
            .overlay(LinearGradient(stops: [
                .init(color: DeckInk.base.opacity(wide ? 0.88 : 0.62), location: 0),
                .init(color: DeckInk.base.opacity(wide ? 0.76 : 0.32), location: 0.36),
                .init(color: .clear, location: 0.76)
            ], startPoint: .leading, endPoint: .trailing))
            .overlay { if solid || contrast == .increased { DeckInk.base.opacity(0.46) } }
            .accessibilityHidden(true)
    }
}

/// Only use space left over after fitting the actual launch status and controls.
struct DeckLaunchSignature: View {
    let pad: Bool

    var body: some View {
        GeometryReader { space in
            if space.size.height >= (pad ? 64 : 46) {
                DeckWordmark(side: pad ? 36 : 28, size: pad ? 22 : 17)
                    .shadow(color: DeckInk.base.opacity(0.5), radius: 6)
                    .padding(.top, pad ? 12 : 0)
            }
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .layoutPriority(-1)
        .allowsHitTesting(false)
    }
}

/// A launch may be shown over any library or custom theme. Its background
/// always has a navy scrim, so keep the status ink paired with that surface.
extension BCDSessionTone {
    var deckLaunchInk: Color {
        switch self {
        case .normal: return DeckInk.shell
        case .soft: return DeckInk.muted
        case .good: return DeckInk.success
        case .warm: return DeckInk.warning
        case .hot: return DeckInk.danger
        }
    }
}
