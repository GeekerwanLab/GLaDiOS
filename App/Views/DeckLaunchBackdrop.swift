// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

/// No network or decoded game assets while the library has no art.
struct DeckLaunchBackdrop: View {
    let wide: Bool

    var body: some View {
        GeometryReader { geo in
            let span = min(geo.size.width, geo.size.height)
            let center = UnitPoint(x: wide ? 0.76 : 0.55, y: wide ? 0.37 : 0.26)
            ZStack {
                LinearGradient(colors: [DeckInk.base, DeckInk.inset], startPoint: .bottomLeading, endPoint: .topTrailing)
                RadialGradient(colors: [DeckInk.ember.opacity(0.22), .clear], center: center,
                               startRadius: 0, endRadius: span * 0.94)
                DeckMark()
                    .frame(width: span * 0.54, height: span * 0.54)
                    .blendMode(.screen)
                    .opacity(0.50)
                    .position(x: geo.size.width * center.x, y: geo.size.height * center.y)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}
