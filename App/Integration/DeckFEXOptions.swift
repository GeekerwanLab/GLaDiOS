// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
import Foundation

/// App-owned settings. The verified compatibility catalog is left intact.
enum DeckFEXOptions {
    static let controls: [(name: String, title: String, note: String)] = [
        ("GLADIOS_FEX_SCALAR", "Scalar arithmetic", "Skip upper-lane merges for proven zeros when AFP is off."),
        ("GLADIOS_FEX_SIMD", "SIMD shuffle and mask", "Simplify vector shuffles and comparison masks."),
        ("GLADIOS_FEX_BITFIELDS", "Bitfield operations", "Fold a shift and mask when the flags are unused."),
        ("GLADIOS_FEX_LEA", "32-bit LEA results", "Only in 64-bit games. Calculate the low 32 bits of eligible addresses."),
        ("GLADIOS_FEX_BRANCH_MOVES", "Conditional register moves", "Only in 64-bit games. Select a register value across eligible forward branches."),
        ("GLADIOS_FEX_SETCC", "Low-byte SETcc", "Only in 64-bit games. Skip merging into a known zero register.")
    ]
    static let keys = Set(controls.map { "env." + $0.name })

    // Capture the process defaults before the first Wine launch. The Wine
    // reader then applies bcd.cfg and the merged game file in that order.
    private static let inherited: [String: String] = {
        var original = [String: String]()
        for control in controls {
            if let p = getenv(control.name) { original[control.name] = String(validatingCString: p) }
        }
        return original
    }()

    /// Force the snapshot at app startup, before a game or tool can export
    /// its settings. Swift initializes the static property exactly once.
    static func captureInheritedEnvironment() {
        _ = inherited
    }

    /// Called only at session boundaries. Preserve launcher-provided values
    /// and remove prior game overrides without changing any settings file.
    static func restoreEnvironment() {
        for control in controls {
            if let value = inherited[control.name] {
                setenv(control.name, value, 1)
            } else {
                unsetenv(control.name)
            }
        }
    }
}
