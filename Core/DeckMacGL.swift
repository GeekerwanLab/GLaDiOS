// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Opt-in extended desktop OpenGL compatibility (immediate mode, matrix stack,
/// relaxed pixel formats) for older Mac games. GameMaker bundles enable the
/// runner path automatically; other games can toggle this per Steam app ID.
enum DeckMacGL {
    private static func key(_ game: UInt32) -> String { "GLaDiOS.mac.glcompat.v1.\(game)" }

    static func enabled(for game: UInt32, defaults: UserDefaults = .standard) -> Bool {
        game != 0 && defaults.bool(forKey: key(game))
    }

    static func setEnabled(_ enabled: Bool, for game: UInt32, defaults: UserDefaults = .standard) {
        guard game != 0 else { return }
        if enabled { defaults.set(true, forKey: key(game)) }
        else { defaults.removeObject(forKey: key(game)) }
    }

    /// Suggest the Desktop OpenGL Compatibility toggle only for OpenGL,
    /// GLU, CGL, or NSOpenGL missing-interface / selector failures.
    static func shouldSuggest(for missingInterface: String) -> Bool {
        if missingInterface.hasPrefix("CGLayer") ||
            missingInterface.hasPrefix("CGLibrary") ||
            missingInterface.hasPrefix("glob") {
            return false
        }
        if missingInterface.hasPrefix("gl") || missingInterface.hasPrefix("glu") ||
            missingInterface.hasPrefix("CGL") || missingInterface.hasPrefix("NSOpenGL") ||
            missingInterface.hasPrefix("-[NSOpenGL") || missingInterface.hasPrefix("+[NSOpenGL") {
            return true
        }
        return false
    }
}
