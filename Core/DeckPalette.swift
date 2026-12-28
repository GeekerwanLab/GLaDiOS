// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// sRGB colors shared by the SwiftUI shell, the restored theme profiles and
/// the standalone controller. The eye, shell and navy come from GLaDiOS.svg.
struct DeckPalette {
    let ground, groundTop, surface, surfaceRaised, panel, stroke: UInt32
    let text, textSoft, accentSoft, success, warning, danger: UInt32

    static let eye: UInt32 = 0xFFAD24
    static let ember: UInt32 = 0xFF822B
    static let navy: UInt32 = 0x091321
    static let shell: UInt32 = 0xF7FAFF

    static let midnight = DeckPalette(
        ground: navy, groundTop: 0x162C41, surface: 0x14273A, surfaceRaised: 0x20384F,
        panel: 0x101F31, stroke: 0x3A536B, text: shell, textSoft: 0xB9CCDF,
        accentSoft: 0xFFB84E, success: 0x80DBC0, warning: 0xFFDA79, danger: 0xFF9790)

    static let porcelain = DeckPalette(
        ground: shell, groundTop: 0xEAF1F8, surface: 0xFFFFFF, surfaceRaised: 0xE3EDF6,
        panel: 0xEFF5FB, stroke: 0xBFCDDA, text: navy, textSoft: 0x425A70,
        accentSoft: 0x963A05, success: 0x086549, warning: 0x804500, danger: 0xAB2436)

    /// Filled controls always have dark lettering. Inline links need a
    /// darker orange on porcelain than on the night surfaces.
    var profile: [String: String] {
        [
            "ground": ground, "groundTop": groundTop, "surface": surface,
            "surfaceRaised": surfaceRaised, "stroke": stroke, "panel": panel,
            "text": text, "textSoft": textSoft, "accent": Self.eye,
            "accentSecondary": Self.ember, "accentSoft": accentSoft,
            "success": success, "warning": warning, "danger": danger, "onAccent": Self.navy
        ].mapValues { String(format: "#%06X", $0) }
    }
}
