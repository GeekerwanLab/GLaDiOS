// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
import Foundation

/// App-owned settings. The verified compatibility catalog is left intact.
enum DeckFEXOptions {
    // The process snapshot and cleanup only need names. Keep the display
    // table lazy and independent of the active profile, even after a downgrade.
    enum Control: String, CaseIterable {
        case scalar = "GLADIOS_FEX_SCALAR"
        case simd = "GLADIOS_FEX_SIMD"
        case bitfields = "GLADIOS_FEX_BITFIELDS"
        case lea = "GLADIOS_FEX_LEA"
        case branchMoves = "GLADIOS_FEX_BRANCH_MOVES"
        case setCC = "GLADIOS_FEX_SETCC"
        case ripLoads = "GLADIOS_FEX_RIP_LOADS"
        case movmskps = "GLADIOS_FEX_MOVMSKPS"
        case blendMask = "GLADIOS_FEX_BLEND_MASK"
        case absolute = "GLADIOS_FEX_WOW64_ABSOLUTE_LOADS"
        case scalarMask = "GLADIOS_FEX_SCALAR_MASK"
        case narrowCompare = "GLADIOS_FEX_NARROW_COMPARE"
        case movzxShift = "GLADIOS_FEX_MOVZX_SHR"
        case shiftALU = "GLADIOS_FEX_SHIFT_ALU"
        case productALU = "GLADIOS_FEX_PRODUCT_ALU"

        var name: String { rawValue }
    }
    enum Target { case both, arm64ec, wow64 }
    enum Group { case common, rip, vector, absolute, scalarMask, integer }

    // Tools/Build/options.py reads the same literal entries for host checks.
    // Targets describe module support. The settings page lists the union.
    static let rows: [(key: Control, target: Target, group: Group, title: String, note: String)] = [
        (.scalar, .both, .common, "Scalar arithmetic", "Skip upper-lane merges for proven zeros when AFP is off."),
        (.simd, .both, .common, "SIMD shuffle and mask", "Simplify vector shuffles and comparison masks."),
        (.bitfields, .both, .common, "Bitfield operations", "Fold a shift and mask when the flags are unused."),
        (.lea, .arm64ec, .common, "32-bit LEA results", "Only in 64-bit games. Calculate the low 32 bits of eligible addresses."),
        (.branchMoves, .arm64ec, .common, "Conditional register moves", "Only in 64-bit games. Select a register value across eligible forward branches."),
        (.setCC, .arm64ec, .common, "Low-byte SETcc", "Only in 64-bit games. Skip merging into a known zero register."),
        (.ripLoads, .arm64ec, .rip, "RIP-relative vector loads", "Only in 64-bit games. Reuse a nearby base address for scalar and vector reads."),
        (.movmskps, .both, .vector, "MOVMSKPS sign bits", "Extract four sign bits with integer vector operations. May increase translation time."),
        (.blendMask, .both, .vector, "BLENDV comparison masks", "Reuse fully defined comparison masks. The effect depends on the instruction sequence."),
        (.absolute, .wow64, .absolute, "WoW64 absolute loads", "Only in 32-bit games. Reuse a nearby address for independent reads. Some workloads run slower."),
        (.scalarMask, .both, .scalarMask, "Scalar comparison masks", "Reuse a scalar comparison mask for BLENDVPS only when scalar arithmetic is active and AFP is off. Does not enable scalar arithmetic."),
        (.narrowCompare, .both, .integer, "Narrow integer comparisons", "Use an immediate operand for eligible 8-bit and 16-bit comparisons."),
        (.movzxShift, .both, .integer, "MOVZX followed by SHR", "Simplify a redundant extract or insert after a zero-extended load and a logical right shift."),
        (.shiftALU, .both, .integer, "Shifted integer operands", "Combine a shift with an eligible ADD, AND, OR or XOR. Some workloads run slower."),
        (.productALU, .both, .integer, "Integer multiply-add", "Combine a low integer product and an addition into MADD. Some workloads run slower.")
    ]
    static let profiles: [String: (fallback: String, group: Group)] = [
        "standard": ("0", .common),
        "standard-apple-m1": ("0", .common),
        "experimental": ("1", .common),
        "research-scalar": ("0", .common),
        "research-scalar-rip": ("0", .rip),
        "research-vector": ("0", .vector),
        "research-wow64-absolute": ("0", .absolute),
        "research-scalar-mask": ("0", .scalarMask),
        "research-integer": ("0", .integer)
    ]

    static let controls = Control.allCases
    static let keys = Set(controls.map { "env." + $0.name })

    // These are requests for a particular reviewed input. The Windows module
    // still decides eligibility. Other profiles keep their compiled defaults.
    static let automatic: [String: (series: String, controls: Set<Control>)] = [
        "research-scalar": ("4bc5ac134dadffa367aea6ee4e9a2a49658d60d45f779041a1d7ef79c4a766a4", [.scalar]),
        "research-scalar-rip": ("1abb4540946f7cd0e2cb1d23e164bce6bab6e29e7c837f2b515ed512c9c87e42", [.scalar]),
        "research-vector": ("5a9cf216fc90035a5a1cbe631eaf31dd8a8fb1469d98632aac01930439c9c263", [.movmskps, .blendMask])
    ]

    static func defaults(profile: String?, series: String?) -> Set<Control> {
        guard let profile, let rule = automatic[profile], rule.series == series else { return [] }
        return rule.controls
    }

    static let bundledDefaults = defaults(
        profile: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String,
        series: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String)
    static let defaultKeys = Set(bundledDefaults.map { "env." + $0.name })

    // Wine has already exported global and game settings, including empty
    // values and late repairs. Never turn an explicit value into a default.
    static func requestDefaults() {
        guard !bundledDefaults.isEmpty else { return }
        let env = ProcessInfo.processInfo.environment
        for name in ["FEX_GDBSERVER", "FEX_GDBSYMBOLS", "FEX_SINGLESTEP", "MADEIRA_LAUNCHER_FULL_SMC"] {
            if let value = env[name], !["", "0", "false", "off", "no"].contains(value.lowercased()) { return }
        }
        if let smc = env["FEX_SMCCHECKS"], !["", "none", "mtrack", "0", "1"].contains(smc.lowercased()) { return }
        fillMissing("1", env: env)
    }

    // After the launch snapshot is restored, a failed game export must
    // not look like an opt-in. Wine may still apply explicit settings.
    static func skipDefaultsForLaunch() {
        guard !bundledDefaults.isEmpty else { return }
        fillMissing("0", env: ProcessInfo.processInfo.environment)
    }

    private static func fillMissing(_ value: String, env: [String: String]) {
        let locked = (env["MADEIRA_ENV_LOCKED"] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        }
        let occupied = Set(env.keys.map { $0.uppercased() }).union(locked)
        for control in bundledDefaults where !occupied.contains(control.name) {
            _ = setenv(control.name, value, 0)
        }
    }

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

@_cdecl("gladios_request_fex_defaults")
public func gladiosRequestFEXDefaults() {
    DeckFEXOptions.requestDefaults()
}
