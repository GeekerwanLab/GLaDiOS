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
        "research-vector": ("5a9cf216fc90035a5a1cbe631eaf31dd8a8fb1469d98632aac01930439c9c263", [.scalar, .movmskps, .blendMask]),
        "research-wow64-absolute": ("fc387b79a4415d5020b205266e367ab2a0d25dc303230b83db009657f09f32d0", [.scalar]),
        "research-scalar-mask": ("6fb84013fa63c60fb30b9da69584d2eb0d4b68ec81199b997ef82ee49139fcad", [.scalar]),
        "research-integer": ("22a136495f9f0237310d967f1ea758ba3c72312dd8747847f77e7156e738bf8f", [.scalar])
    ]

    static func defaults(profile: String?, series: String?) -> Set<Control> {
        guard let profile, let rule = automatic[profile], rule.series == series else { return [] }
        return rule.controls
    }

    // The original three research builds keep their existing combinations.
    static func manualScalarWithSIMD(_ profile: String?) -> Bool {
        guard let profile, let group = profiles[profile]?.group else { return false }
        switch group {
        case .absolute, .scalarMask, .integer: return true
        default: return false
        }
    }

    private static let bundledProfile = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String
    static let bundledDefaults = defaults(
        profile: bundledProfile,
        series: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String)
    static let defaultKeys = Set(bundledDefaults.map { "env." + $0.name })

    // SIMD can block a scalar default. A scalar default can make an
    // explicit mask eligible. Preserve both settings without enabling them.
    static let configurationKeys: Set<String> = {
        guard bundledDefaults.contains(.scalar), manualScalarWithSIMD(bundledProfile) else { return defaultKeys }
        var keys = defaultKeys.union(["env." + Control.simd.name])
        if bundledProfile == "research-scalar-mask" { keys.insert("env." + Control.scalarMask.name) }
        return keys
    }()

    // A local build ID can be reused with another translator. The app can
    // also change its default requests without replacing the Windows DLL.
    static let tuningContext: [String] = {
        let keys = ["GLaDiOSFEXProfile", "GLaDiOSFEXSeries",
                    "GLaDiOSRDR2FEXProfile", "GLaDiOSRDR2FEXSeries"]
        let modules = keys.map { Bundle.main.object(forInfoDictionaryKey: $0) as? String ?? "" }
        return modules + [defaultKeys.sorted().joined(separator: ","),
                          configurationKeys.sorted().joined(separator: ",")]
    }()

    // An explicit setting can change the workload of an ordinary tuning
    // run even when the app never requests that setting by default.
    static let tuningKeys: Set<String> = {
        guard !bundledDefaults.isEmpty, let profile = bundledProfile, let choice = profiles[profile] else { return [] }
        return Set(rows.compactMap { row in
            row.group == .common || row.group == choice.group ? "env." + row.key.name : nil
        })
    }()

    // Wine exports settings on a worker thread. Never retain the environment
    // or let a second, matching export hide a mismatched one.
    final class TrialReader: @unchecked Sendable {
        private let lock = NSLock()
        private var trial: (id: UUID, verify: @Sendable ([String: String]) -> Bool, matched: Bool?)?

        func start(_ id: UUID, verify: @escaping @Sendable ([String: String]) -> Bool) {
            lock.withLock { trial = (id, verify, nil) }
        }

        func observe(_ env: @autoclosure () -> [String: String]) {
            lock.withLock {
                guard let current = trial, current.matched != false else { return }
                trial?.matched = current.verify(env())
            }
        }

        func finish(_ id: UUID) -> Bool {
            lock.withLock {
                guard trial?.id == id else { return false }
                defer { trial = nil }
                return trial?.matched == true
            }
        }
    }
    static let trialReader = TrialReader()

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
        trialReader.observe(ProcessInfo.processInfo.environment)
    }

    // After the launch snapshot is restored, a failed game export must
    // not look like an opt-in. Wine may still apply explicit settings.
    static func skipDefaultsForLaunch() {
        guard !bundledDefaults.isEmpty else { return }
        fillMissing("0", env: ProcessInfo.processInfo.environment)
    }

    private static func fillMissing(_ value: String, env: [String: String]) {
        for control in missingDefaults(value, env: env) {
            _ = setenv(control.name, value, 0)
        }
    }

    static func missingDefaults(_ value: String, env: [String: String]) -> Set<Control> {
        let locked = (env["MADEIRA_ENV_LOCKED"] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        }
        let occupied = Set(env.keys.map { $0.uppercased() }).union(locked)
        // Older SIMD configurations can lose drawing performance with both
        // folds enabled. Keep manual combinations and failed-launch zeros.
        let keepSIMD = value == "1" && manualScalarWithSIMD(bundledProfile)
            && env.contains { $0.key.uppercased() == Control.simd.name && $0.value == "1" }
        return bundledDefaults.filter { control in
            !occupied.contains(control.name) && !(control == .scalar && keepSIMD)
        }
    }

    // The module reads exact names. An alternate spelling still blocks
    // default selection and must leave the process with its game.
    private static let names = Set(controls.map(\.name))

    // Wine can also export ARM64EC call/return settings from global and
    // per-game files. A WINE_HOST_ entry can hide the unprefixed variable.
    // Restore these across sessions without adding them to tuning trials.
    private static let callReturnNames: Set<String> = {
        let keys = ["MADEIRA_FEX_CALLRET_ELIDE", "MADEIRA_FEX_CALLRET_RESERVE_KB", "MADEIRA_FEX_CALLRET_LEAN"]
        return Set(keys + keys.map { "WINE_HOST_" + $0 })
    }()
    private static let sessionNames = names.union(callReturnNames)

    private static var launchNames: Set<String> {
        let aliases = ProcessInfo.processInfo.environment.keys.filter { sessionNames.contains($0.uppercased()) }
        var result = sessionNames.union(aliases)
        // Wine exports the session copy after this snapshot. A small RDR2
        // desktop may need the extended mode table even without the FEX kit.
        result.insert("MADEIRA_EXTENDED_MODES")
        if Bundle.main.object(forInfoDictionaryKey: "GLaDiOSRDR2FEXSeries") != nil {
            result.formUnion(["MADEIRA_POOL_HEAD_RESERVE_MB", "MADEIRA_BG_QOS_DELAY_S",
                              "MADEIRA_ARENA_GUARD", "MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"])
        }
        return result
    }

    // Always use getenv for the bytes, including empty and non-UTF-8 values.
    private static let inherited: [String: [CChar]] = {
        var original = [String: [CChar]]()
        for name in launchNames {
            if let p = getenv(name) {
                original[name] = Array(UnsafeBufferPointer(start: p, count: strlen(p) + 1))
            }
        }
        return original
    }()

    static let inheritedKeys = Set(inherited.keys.compactMap { key -> String? in
        let name = key.uppercased()
        return callReturnNames.contains(name) ? nil : "env." + name
    })

    static var tuningEnvironment: [String: String] {
        inherited.filter { tuningKeys.contains("env." + $0.key.uppercased()) }.mapValues { String(cString: $0) }
    }

    /// A case alias alone cannot turn on an exact, case-sensitive getenv.
    static let inheritedEnabledKeys = Set(controls.compactMap { control in
        inherited[control.name] == [0x31, 0] ? "env." + control.name : nil
    })

    /// Give manual comparisons only the four possible classes of a present
    /// startup value. Never expose arbitrary launcher input to the sidecar.
    static func inheritedSetting(_ name: String) -> String? {
        guard names.contains(name), let bytes = inherited[name] else { return nil }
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
        for name in launchNames.union(inherited.keys) {
            if let value = inherited[name] {
                value.withUnsafeBufferPointer { _ = setenv(name, $0.baseAddress!, 1) }
            } else {
                unsetenv(name)
            }
        }
    }
}

@_cdecl("gladios_request_fex_defaults")
public func gladiosRequestFEXDefaults() {
    DeckFEXOptions.requestDefaults()
}
