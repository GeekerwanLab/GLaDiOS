// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
import Foundation

/// App-owned settings. The verified compatibility catalog is left intact.
enum DeckFEXOptions {
    static let commonControls: [(name: String, title: String, note: String)] = [
        ("GLADIOS_FEX_SCALAR", "Scalar arithmetic", "Skip upper-lane merges for proven zeros when AFP is off."),
        ("GLADIOS_FEX_SIMD", "SIMD shuffle and mask", "Simplify vector shuffles and comparison masks."),
        ("GLADIOS_FEX_BITFIELDS", "Bitfield operations", "Fold a shift and mask when the flags are unused."),
        ("GLADIOS_FEX_LEA", "32-bit LEA results", "Only in 64-bit games. Calculate the low 32 bits of eligible addresses."),
        ("GLADIOS_FEX_BRANCH_MOVES", "Conditional register moves", "Only in 64-bit games. Select a register value across eligible forward branches."),
        ("GLADIOS_FEX_SETCC", "Low-byte SETcc", "Only in 64-bit games. Skip merging into a known zero register.")
    ]
    static let controls = commonControls + [
        ("GLADIOS_FEX_RIP_LOADS", "RIP-relative vector loads", "Only in 64-bit games. Reuse a nearby base address for scalar and vector reads.")
    ]
    static let keys = Set(controls.map { "env." + $0.name })

    // Capture the process defaults before the first Wine launch. The Wine
    // reader then applies bcd.cfg and the merged game file in that order.
    private static let inherited: [String: [CChar]] = {
        var original = [String: [CChar]]()
        for control in controls {
            if let p = getenv(control.name) {
                // Environment values are NUL-terminated bytes, including a
                // single NUL for an explicitly set, empty override.
                original[control.name] = Array(UnsafeBufferPointer(start: p, count: strlen(p) + 1))
            }
        }
        return original
    }()

    /// Report presence conservatively for case-insensitive configuration
    /// comparisons, even if Foundation omitted a non-UTF-8 inherited value.
    /// Only the known settings are exposed.
    static let inheritedKeys: Set<String> = {
        var selected = Set(inherited.keys.map { "env." + $0 })
        for name in ProcessInfo.processInfo.environment.keys {
            let key = "env." + name.uppercased()
            if keys.contains(key) { selected.insert(key) }
        }
        return selected
    }()

    /// Match the module's exact, case-sensitive getenv and "1" test.
    static let inheritedEnabledKeys = Set(inherited.compactMap { name, bytes in
        bytes == [0x31, 0] ? "env." + name : nil
    })

    /// Give manual comparisons only the four possible classes of a present
    /// startup value. Never expose arbitrary launcher input to the sidecar.
    static func inheritedSetting(_ name: String) -> String? {
        guard let bytes = inherited[name] else { return nil }
        switch bytes {
        case [0]: return ""
        case [0x30, 0]: return "0"
        case [0x31, 0]: return "1"
        default: return "?"
        }
    }

    /// Force the snapshot at app startup, before a game or tool can export
    /// its settings. Swift initializes the static property exactly once.
    static func captureInheritedEnvironment() {
        _ = inheritedKeys
        _ = inheritedEnabledKeys
    }

    /// Called only at session boundaries. Preserve launcher-provided values
    /// and remove prior game overrides without changing any settings file.
    static func restoreEnvironment() {
        for control in controls {
            if let value = inherited[control.name] {
                value.withUnsafeBufferPointer { _ = setenv(control.name, $0.baseAddress!, 1) }
            } else {
                unsetenv(control.name)
            }
        }
    }
}
