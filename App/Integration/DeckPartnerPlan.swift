// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation
import CryptoKit

/// The Wine bridge applies the game profile *after* the launcher resolves
/// Steam launch options. Carry the identity once and read the final DLL list
/// only when the bridge is ready to build its per-session links.
final class DeckLibraryRequest: @unchecked Sendable {
    static let current = DeckLibraryRequest()
    private let lock = NSLock()
    private var pending: (app: Int, ea: Bool)?

    func stage(app: Int?, ea: Bool) {
        lock.withLock { pending = app.map { ($0, ea) } }
    }

    func take(app: Int?, existing: String?) -> String? {
        let request = lock.withLock {
            defer { pending = nil }
            return pending
        }
        guard let request, app == request.app else { return nil }
        return DeckPartnerPlan.optionalLibraries(app: request.app, ea: request.ea, existing: existing)
    }
}

@_cdecl("ideck_finalize_game_libraries")
public func ideckFinalizeGameLibraries() -> Int32 {
    let game = getenv("MADEIRA_STEAM_HOST_APPID").flatMap { Int(String(cString: $0)) }
    let existing = getenv("MADEIRA_OPTIN_DLLS").map { String(cString: $0) }
    guard let libraries = DeckLibraryRequest.current.take(app: game, existing: existing) else { return 0 }
    return setenv("MADEIRA_OPTIN_DLLS", libraries, 1) == 0 ? 1 : 0
}

enum DeckPartnerPlan {
    static let hotPursuit = 1328660

    /// Use the installed EA Desktop browser only for a known Steam-to-EA option.
    static func usesInstalledEABrowser(app: Int, ea: Bool) -> Bool {
        ea && (app == 1282690 || app == 1262560 || app == hotPursuit)
    }

    /// Only return a replacement if this session needs a change. Auto-tune
    /// may already have selected other libraries, e.g. dbgcore after a crash.
    static func optionalLibraries(app: Int, ea: Bool = false, existing: String? = nil) -> String? {
        var required: [String]
        if app == 4115450 || app == 4150720 {
            // PBZ and PUKEY GODDESS SHOT TRICK import tbs before their first
            // window, and their UE5 Electra players use the optional Media
            // Foundation H.264 and AAC decoders.
            required = ["tbs", "msmpeg2vdec", "msauddecmft"]
        } else if ea && app > 0 {
            // EASteamLauncher imports RstrtMgr. Its service also requires msi.
            required = ["rstrtmgr", "msi"]
            if usesInstalledEABrowser(app: app, ea: ea) {
                // The installed EA service uses MSI's imports. Its browser imports DXVA2.
                required += ["mspatcha", "odbccp32", "sxs", "dxva2"]
            }
        } else {
            return nil
        }
        return mergingLibraries(required, existing: existing)
    }

    static func mergingLibraries(_ required: [String], existing: String?) -> String? {
        guard let existing else { return required.joined(separator: ",") }
        // WineProcessBridge accepts plain names, with or without .dll.
        // Preserve an explicit disable, an unknown format or a user override.
        let names = existing.lowercased().split { ",; ".contains($0) }
        guard !names.isEmpty, names.allSatisfy({ name in
            !["0", "no", "off", "none", "false"].contains(name)
                && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }) else { return nil }
        let extra = required.filter { part in
            !names.contains { $0 == part || $0 == part + ".dll" }
        }
        return extra.isEmpty ? nil : ([existing] + extra).joined(separator: ",")
    }

    /// Wine re-exports bcd.cfg and the game file after the Swift launch worker.
    /// Keep the merged list in the session copy so a later env line cannot
    /// silently replace it. User profiles and the global file stay untouched.
    static func sessionSettings(app: Int, ea: Bool, active: String, global: [String: String],
                                inherited: String?, launcher: [String] = [], tuned: Set<String> = [],
                                installing: Bool = false, eaRenderer: String? = nil,
                                hasEnvironment: (String) -> Bool = { _ in false },
                                allowReturnReserve: () -> Bool = { true }) -> String? {
        let key = "env.MADEIRA_OPTIN_DLLS"
        let values = global.merging(MadeiraConfig.parse(active)) { $1 }
        var extra = [String]()
        if let list = optionalLibraries(app: app, ea: ea, existing: values[key] ?? inherited) {
            extra.append(key + " = " + list)
        }
        // Watch Dogs 2 can spend minutes recompiling the same page before
        // showing Ubisoft Connect. FEX checks hot blocks per instruction.
        if app == 447040, !ea, !installing, values["env.MADEIRA_SMC_HOT_PAGE"] == nil,
           values["env.FEX_SMCCHECKS"] == nil {
            extra.append("env.MADEIRA_SMC_HOT_PAGE = 64")
        }
        // Select the browser's address layout as a unit before allocating
        // JIT. First-run installers use only the optional DLLs above.
        if usesInstalledEABrowser(app: app, ea: ea), !installing, !launcher.isEmpty {
            // The generic chromium-top-window-reserve retry can be kept from
            // an earlier run. Its partial 64 GiB mapping collides with EA's
            // browser pools. Only supersede that exact, auto-generated pair.
            let retry: Set<String> = ["oversize-reserve", "oversize-reserve-min-mb"]
            let reserves = Set(values.keys.filter { $0.hasPrefix("oversize-reserve") })
            let replaceRetry = reserves == retry && retry.isSubset(of: tuned)
                && retry.isDisjoint(with: global.keys)
                && values["oversize-reserve"] == "1" && values["oversize-reserve-min-mb"] == "65000"
            var defaults = MadeiraConfig.parse(launcher.joined(separator: "\n"))
            // A launch may use EA's own render process for the Qt web channel.
            // Pair the allocator with the checked thread reaper in the session
            // copy only. Preserve explicit browser and helper settings.
            let browser = "env.MADEIRA_EA_CEF"
            let pools = "env.MADEIRA_EA_BROWSER_POOLS"
            let reaper = "env.MADEIRA_THREAD_REAP_CHECKED"
            if eaRenderer == "separate", defaults[browser] == "1",
               defaults["env.MADEIRA_SC_PA_POOLS"] == "2",
               defaults[pools] == nil, defaults[reaper] == nil,
               [browser, pools, reaper, browser + "_FLAGS", browser + "_CMDLINE",
                "env.MADEIRA_CHILD_ARGS", "env.MADEIRA_CEF_POOL_IMAGES"].allSatisfy({ values[$0] == nil }) {
                defaults[browser] = "0"
                defaults[pools] = "1"
                defaults[reaper] = "1"
            }
            if (reserves.isEmpty || replaceRetry), !defaults.isEmpty,
               defaults.allSatisfy({ values[$0.key] == nil || values[$0.key] == $0.value }) {
                if replaceRetry { extra.append("oversize-reserve = 0") }
                for (name, value) in defaults.sorted(by: { $0.key < $1.key }) where values[name] == nil {
                    extra.append(name + " = " + value)
                }
                for name in ["pool-split", "env.MADEIRA_X64_IMAGE_NOCOPY"] where values[name] == nil {
                    extra.append(name + " = 1")
                }
                // Both racing games can leave several GB of the FEX arena in
                // exited EA helpers. Keep the return-stack override opt-in.
                let standardEA = defaults[browser] == "1" && defaults["env.MADEIRA_SC_PA_POOLS"] == "2"
                if (app == 1262560 || app == hotPursuit), standardEA {
                    if values["env.MADEIRA_FEX_ARENA"] == nil, values["env.MADEIRA_FEX_ARENA_REAP"] == nil {
                        extra.append("env.MADEIRA_FEX_ARENA_REAP = 1")
                    }
                    if mayAddReturnReserve(active, global: global, launcher: launcher, tuned: tuned),
                       allowReturnReserve() {
                        extra.append("env.MADEIRA_FEX_CALLRET_RESERVE_KB = 64")
                    }
                    if app == 1262560, values["env.MADEIRA_NFS13_WINDOW"] == nil {
                        extra.append("env.MADEIRA_NFS13_WINDOW = 1")
                    }
                    if app == hotPursuit {
                        // EA waits 15 s for the suspended game. On M5 its
                        // optional overlay delayed resume by over a minute.
                        // Leave the launcher, services and login intact.
                        // Use EA's 32-bit helper budget and avoid invalidating
                        // sections that never held executable code.
                        let session = [("WINEDLLOVERRIDES", "igo64="),
                                       ("MADEIRA_WOW_MIN_FREE_GB", "2"),
                                       ("MADEIRA_FEX_SECTION_SKIP", "1")]
                        for (name, value) in session where values["env." + name] == nil
                            && defaults["env." + name] == nil && !hasEnvironment(name) {
                            extra.append("env." + name + " = " + value)
                        }
                        // The 32-bit EA helper also probes Vulkan. Use the
                        // bundled loader for this session unless the user
                        // chose a driver or explicitly switched it off.
                        if values["vulkan"] == nil, defaults["vulkan"] == nil,
                           values["env.MADEIRA_VULKAN_LIBRARY"] == nil,
                           !hasEnvironment("MADEIRA_VULKAN_LIBRARY") {
                            extra.append("vulkan = moltenvk")
                        }
                    }
                }
                // Keep FEX code in the lower run when available. Otherwise
                // the EA helpers can exhaust the image pool before D3D loads.
                // The pool-low-no-region-c retry supplies only a margin. It
                // needs the low region that the previous session requested.
                let margin = "pool-low-margin"
                let retryLow = tuned.contains(margin) && global[margin] == nil && values[margin] == "112"
                let customPool = values.keys.contains { key in
                    if key == margin && retryLow { return false }
                    if app == hotPursuit && key == "pool-split-retry" { return false }
                    return key == "pool" || (key.hasPrefix("pool-") && key != "pool-split")
                        || key.hasPrefix("exe-window") || (app == hotPursuit && key == "env.MADEIRA_NO_EXE_WINDOW")
                }
                if !customPool, (values["pool-split"] ?? "1") == "1" {
                    extra += ["pool-low = 1", "pool-page-fit = 1"]
                    if app == hotPursuit, standardEA {
                        // The fixed image needs 448 MiB on build 10351285.
                        // Preserve automatic measurement and both upper runs.
                        extra.append("pool-above-window = 1")
                        if values[margin] == nil { extra.append("pool-low-margin = 32") }
                        if values["pool-split-retry"] == nil { extra.append("pool-split-retry = 1") }
                        for key in ["env.MADEIRA_POOL_LOW_IMAGES", "env.MADEIRA_POOL_RECYCLE_IMAGES"]
                            where values[key] == nil {
                            extra.append(key + " = 1")
                        }
                        if values["env.MADEIRA_POOL_CODE_FOREGROUND"] == nil,
                           values["env.MADEIRA_POOL_CARVE_MERGE"] == nil,
                           values["env.MADEIRA_POOL_CODE_KEEP_BIG"] == nil {
                            extra.append("env.MADEIRA_POOL_CODE_FOREGROUND = 1")
                        }
                        // Narrow the installed EA launcher's VC helper rule
                        // to its own directory. Leave first-run installs alone.
                        if values["env.MADEIRA_SPAWN_BLOCK"] == nil {
                            extra.append(#"env.MADEIRA_SPAWN_BLOCK = \EA Desktop\VC\vc_redist-"#)
                        }
                    }
                }
            }
        }
        return extra.isEmpty ? nil : active + "\n" + extra.joined(separator: "\n") + "\n"
    }

    // Only the optional EA return-stack line uses these guards. Preserve the
    // original text and let Wine decide which explicit value takes precedence.
    private static let returnNames: Set<String> = {
        let keys = ["MADEIRA_FEX_CALLRET_ELIDE", "MADEIRA_FEX_CALLRET_RESERVE_KB"]
        return Set(keys + keys.map { "WINE_HOST_" + $0 })
    }()
    private static let returnKeys = Set(returnNames.map { "ENV." + $0 })

    private static func returnReserveFree(_ text: String) -> Bool {
        text.utf8.count <= 65_535 && !text.utf8.contains(0) &&
            returnKeys.isDisjoint(with: redDeadKeys(text, includeLocks: true))
    }

    private static func mayAddReturnReserve(_ active: String, global: [String: String],
                                            launcher: [String], tuned: Set<String>) -> Bool {
        guard returnReserveFree(active), returnReserveFree(launcher.joined(separator: "\n")),
              tuned.allSatisfy({ returnReserveFree($0 + "=") }) else { return false }
        return global.allSatisfy { returnReserveFree($0.key + "=" + $0.value) }
    }

    private static func returnReserveUnclaimed() -> Bool {
        guard let keys = redDeadGlobalKeys(includeLocks: true), returnKeys.isDisjoint(with: keys),
              !returnNames.contains(where: { getenv($0) != nil }),
              !ProcessInfo.processInfo.environment.keys.contains(where: { returnNames.contains($0.uppercased()) })
        else { return false }
        guard let lock = getenv("MADEIRA_ENV_LOCKED") else { return true }
        guard let value = String(validatingCString: lock) else { return false }
        return !value.split(separator: ",").contains {
            returnNames.contains($0.trimmingCharacters(in: .whitespaces).uppercased())
        }
    }

    // A comment followed by a standalone CR can hide the only assignment
    // from the earlier LF-based file-selection step. Veto without re-exporting.
    static func allowEAReturnReserve(entry: String?, profileURL: URL?) -> Bool {
        guard returnReserveFree(entry ?? ""), let profileURL else { return false }
        do {
            return returnReserveFree(try String(contentsOf: profileURL, encoding: .utf8))
        } catch CocoaError.fileReadNoSuchFile {
            return true
        } catch {
            return false
        }
    }

    static let redDead = 1174180

    // WineProcessBridge accepts all Foundation newlines and trims the
    // variable name again after "env.". An empty value still disables the
    // preset. Read keys only, without changing the writer or its precedence.
    private static func redDeadKeys(_ text: String, includeLocks: Bool = false) -> Set<String> {
        var keys = Set<String>()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
            let pair = line as NSString
            let equals = pair.range(of: "=")
            guard equals.location != NSNotFound else { continue }
            var key = pair.substring(to: equals.location).trimmingCharacters(in: .whitespaces).uppercased()
            if key.hasPrefix("ENV.") {
                key = "ENV." + key.dropFirst(4).trimmingCharacters(in: .whitespaces)
            }
            keys.insert(key)
            if includeLocks && key == "ENV.MADEIRA_ENV_LOCKED" {
                for field in pair.substring(from: NSMaxRange(equals)).split(separator: ",") {
                    keys.insert("ENV." + field.trimmingCharacters(in: .whitespaces).uppercased())
                }
            }
        }
        return keys
    }

    private static func redDeadGlobalKeys(includeLocks: Bool = false) -> Set<String>? {
        guard let url = MadeiraConfig.url else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
        guard data.count <= 65_535, !data.contains(0) else { return nil }
        // Like the bridge, fall back per LF-delimited line for mixed files.
        // Keep the byte reader's UTF-8 keys as well, including its initial BOM.
        let utf8 = String(decoding: data, as: UTF8.self)
        var keys = redDeadKeys(utf8, includeLocks: includeLocks)
        if String(data: data, encoding: .utf8) == nil {
            for row in data.split(separator: 10) {
                guard let text = String(data: row, encoding: .utf8) ?? String(data: row, encoding: .isoLatin1)
                else { return nil }
                keys.formUnion(redDeadKeys(text, includeLocks: includeLocks))
            }
        }
        return keys
    }

    // The native and Foundation parsers accept different newline sets.
    // Treat empty, locked and case-variant overrides as explicit too.
    private static func redDeadAllows(_ keys: Set<String>, prior: String, global: Set<String>,
                                      tuned: Set<String>, environment: [String: String]) -> Bool {
        let blocked = redDeadKeys(prior).union(global.map { $0.uppercased() }).union(tuned.map { $0.uppercased() })
        let locked = (environment["MADEIRA_ENV_LOCKED"] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces).uppercased()
        }
        let inherited = Set(environment.keys.map { $0.uppercased() }).union(locked)
        return keys.allSatisfy { key in
            !blocked.contains(key.uppercased()) &&
                (!key.hasPrefix("env.") || !inherited.contains(String(key.dropFirst(4))))
        }
    }

    /// Only the unedited, signed v17 small-memory recommendation was tested.
    /// Recognize the exact bytes even after a launcher or tuning prefix. Do
    /// not rewrite the signed list, a stored profile or the game's graphics.
    private static func redDeadMemorySettings(active: String, global: Set<String>, tuned: Set<String>,
                                               memory: UInt64, series: String?, environment: [String: String]) -> String? {
        guard (7 << 30 ..< 9 << 30).contains(memory),
              series == "674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c" else { return nil }
        let bytes = Data(active.utf8)
        let profile = bytes.suffix(2_238)
        let prefix = bytes.dropLast(profile.count)
        guard prefix.isEmpty || prefix.last == 10,
              SHA256.hash(data: profile).map({ String(format: "%02x", $0) }).joined()
                == "d6c4f8cc55937284ac585dbec9ee26caf3115318d2f78df0234b1500231764d3" else { return nil }

        let lines = [
            "env.MADEIRA_POOL_HEAD_RESERVE_MB = 192",
            "env.MADEIRA_BG_QOS_DELAY_S = 60",
            "swap-min-mb = 2", "swap-images = 1",
            "adaptive-gpu-pressure = 1", "rdr2-visible-frames = 1",
            "env.MADEIRA_ARENA_GUARD = 1", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"
        ]
        let keys = Set(MadeiraConfig.parse(lines.joined(separator: "\n")).keys)
            .union(["rdr2-fex", "swap-min-kb", "env.MADEIRA_SWAP_COVERAGE", "env.MADEIRA_SWAP_MIN_KB"])
        guard redDeadAllows(keys, prior: String(decoding: prefix, as: UTF8.self), global: global,
                            tuned: tuned, environment: environment) else { return nil }
        return active + lines.joined(separator: "\n") + "\n"
    }

    static func redDeadSettings(active: String, global: Set<String>, tuned: Set<String>,
                                memory: UInt64, series: String?, environment: [String: String],
                                displayPixels: Int? = nil) -> String? {
        guard active.utf8.count <= 65_535, !active.utf8.contains(0) else { return nil }
        let preset = redDeadMemorySettings(active: active, global: global, tuned: tuned,
                                           memory: memory, series: series, environment: environment)
        // Both Wine and DXMT filter by total desktop pixels. At 1160x536
        // this drops 960x720 and RDR2 can fault just after the RAM warning.
        // Only request the 4x list when it can restore that mode. Keep user
        // edits and the original desktop, even on a custom game profile.
        let required = 960 * 720
        let key = "env.MADEIRA_EXTENDED_MODES"
        guard let displayPixels, (required / 4 ..< required).contains(displayPixels),
              MadeiraConfig.parse(active)["env.DXMT_WSI_MODE_TABLE"] == "1",
              redDeadAllows([key], prior: active, global: global, tuned: tuned, environment: environment)
        else { return preset }
        let base = preset ?? active
        let text = base + (base.utf8.last == 10 ? "" : "\n") + key + " = 1\n"
        return text.utf8.count <= 65_535 ? text : preset
    }

    static func launchSettings(app: Int, ea: Bool, active: String, launcher: [String],
                               tuned: Set<String>, installing: Bool, displayPixels: Int? = nil,
                               originalAllowsReserve: () -> Bool = { true }) -> String? {
        if app == redDead {
            guard !ea, !installing, let keys = redDeadGlobalKeys() else { return nil }
            return redDeadSettings(active: active, global: keys, tuned: tuned,
                                   memory: ProcessInfo.processInfo.physicalMemory,
                                   series: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSRDR2FEXSeries") as? String,
                                   environment: ProcessInfo.processInfo.environment, displayPixels: displayPixels)
        }
        return sessionSettings(app: app, ea: ea, active: active, global: MadeiraConfig.all(),
                        inherited: getenv("MADEIRA_OPTIN_DLLS").map { String(cString: $0) },
                        launcher: launcher, tuned: tuned, installing: installing,
                        eaRenderer: getenv("IDECK_EA_RENDERER").map { String(cString: $0) },
                        hasEnvironment: { getenv($0) != nil },
                        allowReturnReserve: { returnReserveUnclaimed() && originalAllowsReserve() })
    }

    static func prepareSession(app: Int, ea: Bool, launcher: [String], tuned: Set<String>,
                               installing: Bool, displayPixels: Int? = nil,
                               originalAllowsReserve: () -> Bool = { true }) throws -> Bool {
        guard ea || app == 447040 || app == redDead, let url = MadeiraConfig.gameURL else { return false }
        let path = getenv("MADEIRA_CFG_GAME").map { String(cString: $0) } ?? ""
        let active = path.isEmpty ? "" : try String(contentsOfFile: path, encoding: .utf8)
        guard let text = launchSettings(app: app, ea: ea, active: active, launcher: launcher,
                                       tuned: tuned, installing: installing, displayPixels: displayPixels,
                                       originalAllowsReserve: originalAllowsReserve),
              app != redDead || text.utf8.count <= 65_535
        else { return false }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return setenv("MADEIRA_CFG_GAME", url.path, 1) == 0
    }

    /// Only inspect Steam's public Windows handoff for this app. The URL itself
    /// stays with the Steam client. Never open it via UIKit or look for it on disk.
    static func usesEA(_ options: [SteamLaunchOption]?, app: Int, selected: UInt32? = nil) -> Bool {
        guard app > 0, let options else { return false }
        return options.contains { entry in
            // Preflight scans all entries. At launch, match Steam's original
            // key, allowing a single unindexed entry from an old cache.
            if let selected, entry.index != selected,
               !(selected == 0 && entry.index == nil && options.count == 1) { return false }
            guard entry.betaKey.isEmpty, ["", "0"].contains(entry.requiredDLC ?? ""),
                  entry.oslist.isEmpty || entry.oslist.lowercased().split(separator: ",").contains("windows"),
                  ["", "none", "default"].contains(entry.type.lowercased()) else { return false }
            let route = entry.executable.lowercased().split(separator: "?", maxSplits: 1,
                                                           omittingEmptySubsequences: false).first
            return route == "steam2ea://launchgame/\(app)" || route == "link2ea://launchgame/\(app)"
        }
    }

    // After a failed start or an in-game quit, the two EA services can
    // outlive both launchers. Never stop or reclassify the actual services.
    // Filter only the verdict's copy. The regular Dock grace period, host
    // checks and any other running program still veto a session end.
    static func hotPursuitEnd(_ table: DockProcessTable, enabled: Bool, rendered: Bool, closing: Bool,
                              steamFinished: () -> Bool) -> DockProcessTable {
        guard enabled, table.complete, table.untracked == 0 else { return table }
        let inGameExit = rendered && !closing
        let grace = inGameExit ? 15.0 : 3.0
        let games = table.processes.filter { $0.fileName == "nfs11remastered.exe" }
        guard !games.isEmpty, games.allSatisfy({ !$0.helper && !$0.running && $0.endedAgo.isFinite && $0.endedAgo >= grace }),
              !table.processes.contains(where: { $0.running && ["easteamlauncher.exe", "eadesktop.exe"].contains($0.fileName) })
        else { return table }
        let root = #"c:\program files\electronic arts\ea desktop\"#
        var result = table
        var resident = false
        var finishedLaunchers = Set<String>()
        for (index, p) in table.processes.enumerated() where !p.helper {
            let path = SteamLaunchScene.path(p.path)
            guard path.hasPrefix(root) else { continue }
            let parts = path.dropFirst(root.count).split(separator: "\\", omittingEmptySubsequences: false)
            guard (2...3).contains(parts.count), parts[parts.count - 2] == "ea desktop" else { continue }
            if parts.count == 3 {
                let version = parts[0]
                guard version.first?.isNumber == true, version.last?.isNumber == true,
                      version.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 || $0 == 45 }) else { continue }
            }
            switch p.fileName {
            case "eabackgroundservice.exe", "ealocalhostsvc.exe":
                if p.running { resident = true }
            case "easteamlauncher.exe", "eadesktop.exe":
                // A clean launcher exit can otherwise mask the game's error.
                guard !p.running, p.status == 0, !p.crashReported else { continue }
                if p.endedAgo.isFinite, p.endedAgo >= 3, games.allSatisfy({ $0.endedAgo >= p.endedAgo }) {
                    finishedLaunchers.insert(p.fileName)
                }
            default: continue
            }
            result.processes[index].helper = true
        }
        // A rendered game may be uploading a save. Require both clients
        // to have shut down normally as well as a final Steam report.
        guard !inGameExit || finishedLaunchers.count == 2 else { return table }
        return resident && steamFinished() ? result : table
    }

    /// A read-only first-run check. Calling prepare() here would consume reset
    /// requests, write the batch and flip the game's "run next time" choice.
    static func needsWeb(_ game: DockGame, drive: URL, prefix: URL, skip: Set<String>) -> Bool {
        let ledger = DockInstallLedger.load(prefix: prefix)
        let request = ledger.request(game.id)
        guard request != .record else { return false }
        let reset = request == .reset || request == .resetSignOut
        guard reset || !DockInstallers.flag("MADEIRA_DOCK_INSTALL_CHOICE") || ledger.runsNext(game.id) else {
            return false
        }
        let installers = DockInstallers.found(game, drive: drive).processes.filter {
            DockInstallScripts.isEAAppInstaller($0.executable)
                && !skip.contains(DockInstallScripts.label($0.run).lowercased())
                && DockInstallers.isFile($0.executable, drive: drive)
        }
        guard !installers.isEmpty else { return false }
        if reset { return true }
        let records = DeckInstallRecords(installers, prefix: prefix)
        return installers.contains { !records.marked($0.run) }
    }
}

/// One snapshot per planning step. A reset or an installer may change the
/// registry between the preflight, the actual plan and the next launch.
struct DeckInstallRecords {
    private var recorded = [SteamInstallRun: UInt32]()

    init(_ processes: [SteamInstallProcess], prefix: URL) {
        let runs = Set(processes.map(\.run))
        for (hive, group) in Dictionary(grouping: runs, by: \.hive) {
            let url = prefix.appendingPathComponent(hive == .machine ? "system.reg" : "user.reg")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let keys = Set(group.flatMap(SteamInstallScripts.keys))
            let selected = Self.sections(text, keys: keys)
            for run in group {
                recorded[run] = DockInstallScripts.recorded(run, in: selected)
            }
        }
    }

    func value(_ run: SteamInstallRun) -> UInt32? { recorded[run] }
    func marked(_ run: SteamInstallRun) -> Bool { (recorded[run] ?? 0) >= run.value }

    /// Scan the hive once. Keep all matching sections in their original order
    /// so Wine's two registry views, duplicates and escaping still go through
    /// the same parser. Unusual keys with embedded delimiters use the full text.
    private static func sections(_ source: String, keys: Set<String>) -> String {
        guard !keys.contains(where: { $0.utf8.contains(93) }) else { return source }
        let wanted = Set(keys.map { ("[" + SteamInstallScripts.escape($0) + "]").lowercased() })
        var text = source
        var selected = [UInt8]()
        text.withUTF8 { bytes in
            var keep = false
            var start = 0
            while start < bytes.endIndex {
                let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
                if bytes[start] == 91 { // [
                    keep = false
                    if let close = bytes[start..<end].firstIndex(of: 93) { // ]
                        let header = String(decoding: bytes[start...close], as: UTF8.self)
                        keep = wanted.contains(header.lowercased())
                    }
                }
                if keep { selected.append(contentsOf: bytes[start..<end]); selected.append(10) }
                start = end + 1
            }
        }
        return String(decoding: selected, as: UTF8.self)
    }
}
#endif
