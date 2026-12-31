// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Use the game's final Metal surface. Never resize its render targets or
/// change its desktop, pointer coordinates or saved graphics preferences.
struct DeckMacFX: Equatable {
    let input: CGSize
    let output: CGSize

    init?(input: CGSize, viewport: CGSize) {
        let w = input.width, h = input.height
        guard (1...16384).contains(w), (1...16384).contains(h),
              w.rounded() == w, h.rounded() == h,
              (1...16384).contains(viewport.width), (1...16384).contains(viewport.height) else { return nil }
        let factor = min(2, viewport.width / w, viewport.height / h)
        guard factor > 1 else { return nil }
        let x = (w * factor).rounded(), y = (h * factor).rounded()
        guard x > w, y > h else { return nil }
        self.input = input
        output = CGSize(width: x, height: y)
    }

    private static func key(_ game: UInt32) -> String { "GLaDiOS.mac.spatial.v1.\(game)" }

    static func enabled(for game: UInt32, defaults: UserDefaults = .standard) -> Bool {
        game != 0 && defaults.bool(forKey: key(game))
    }

    static func setEnabled(_ enabled: Bool, for game: UInt32, defaults: UserDefaults = .standard) {
        guard game != 0 else { return }
        if enabled { defaults.set(true, forKey: key(game)) }
        else { defaults.removeObject(forKey: key(game)) }
    }
}
