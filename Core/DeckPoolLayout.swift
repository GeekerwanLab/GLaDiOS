// SPDX-License-Identifier: GPL-3.0-only
// GLaDiOS 2026-12-23. The main pool holds images and anonymous allocations.
// Keeping it above the game leaves a separate lower run for FEX code.
import Foundation

enum DeckPoolLayout {
    static let window = 708
    static let main = 280
    static let margin = 32
    static let prefix = 28
    static let suffix = main - prefix
    static let phantomID = 4115450
    static let gtaEnhancedID = 3240220
    static let phantomWindow = 480
    static let phantomMain = 448
    static let phantomLarge = 272
    static let phantomSmall = phantomMain - phantomLarge
    static let kingdomComeID = 1771300
    static let stellarBladeID = 3489700
    static let stellarBladeWindow = 352
    static let handoff = Notification.Name("iDeck.releaseLaunchSpace.v1")

    // Inject only into the temporary launch settings, never a profile file.
    private static func poolConfig(_ size: Int) -> String {
        """
        pool = \(size)
        pool-above-window = 1
        pool-low = 1
        pool-low-margin = \(margin)
        pool-page-fit = 1
        pool-split = 1
        pool-window-cut = 1
        """
    }
    static let baseConfig = "exe-window-mb = \(window)\n" + poolConfig(main)

    private static func requiresDockMatch(_ id: Int?) -> Bool {
        id == phantomID || id == kingdomComeID || id == gtaEnhancedID || id == stellarBladeID
    }

    static func launchID(_ profile: Int?, dockGame: Int?, installing: Bool) -> Int? {
        if requiresDockMatch(profile) && (installing || dockGame != profile) { return nil }
        return profile
    }

    static func usesLaunchDefaults(_ id: Int?, dockGame: Int?) -> Bool {
        id == 2358720 || (id == dockGame && requiresDockMatch(id))
    }

    // The Windows ARM game module fails during Scaleform startup on the bridge.
    // Ask the stock launcher for its bundled x64 module only on dual builds.
    static func dockArguments(_ user: String, steamID: Int, folder: URL, option: UInt32,
                              executable: String?, arguments: String?) -> String {
        guard steamID == kingdomComeID, !user.lowercased().contains("sys_dll_game"),
              arguments?.lowercased().contains("sys_dll_game") != true else { return user }
        let directory = "Bin/Win64MasterMasterSteamPGO"
        if let executable {
            let path = executable.replacingOccurrences(of: "\\", with: "/").lowercased()
            let normal = directory.lowercased() + "/kingdomcome.exe"
            guard path == normal || path == "./" + normal || path == "kingdomcome.exe" else { return user }
        } else if option != 0 { return user }
        let bin = folder.appendingPathComponent(directory, isDirectory: true)
        for file in ["KingdomCome.exe", "WHGame.dll", "WHGameArm.dll"] {
            let url = bin.appendingPathComponent(file)
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return user }
        }
        return (user.isEmpty ? "" : user + " ") + "+sys_dll_game WHGame"
    }

    // GTA V Enhanced on iPhone 15 Pro Max. With just these two runs the
    // clipped lower census starts at the JIT floor, but first-fit can begin
    // several pages below it. The upper placeholder can still hold all image
    // copies and leaves 496 MiB for code after the default 128 MiB margin.
    static func gtaUpperRun(steamID: Int?, requested: Int, single: Int,
                            earlyBase: UInt, earlySize: UInt,
                            runs: [(base: UInt, size: UInt)]) -> Int? {
        let lower: UInt = 0x119000000, upper: UInt = 0x148000000
        guard steamID == gtaEnhancedID, requested == 896 << 20, single == 624 << 20,
              earlyBase == upper, earlySize == 608 << 20,
              runs.count == 2, runs[0].base == lower, runs[0].size == UInt(single),
              runs[1].base == upper, runs[1].size >= earlySize, runs[1].size < UInt(single)
        else { return nil }
        return Int(earlySize)
    }

    // A Mac image must fit in one run. A short run at the end of our unused
    // Windows reservation can be extended by returning just that reservation.
    // Require both the constructor's record and a fresh measurement of the gap.
    static func needsMacWindow(requested: Int, earlyBase: UInt, earlySize: UInt,
                               runs: [(base: UInt, size: UInt)]) -> Bool {
        let window: UInt = 128 << 20
        guard (1...(512 << 20)).contains(requested), earlyBase == 0x140000000 + window,
              earlySize >= 256 << 20, earlySize < UInt(requested), earlySize % (16 << 20) == 0,
              earlySize + window >= UInt(requested) else { return false }
        var end: UInt = 0, enough = false
        for run in runs {
            guard run.base >= end, run.size > 0, run.size < UInt(requested),
                  run.base <= UInt.max - run.size else { return false }
            end = run.base + run.size
            if run.base < earlyBase, end > earlyBase - window { return false }
            if run.base == earlyBase { enough = run.size + window >= UInt(requested) }
        }
        return enough
    }

    #if canImport(Darwin)
    // A matching record alone is insufficient. vm_region_64 may return
    // a different mapping starting above the requested address.
    static func isPrivateReservation(base: vm_address_t, size: vm_size_t) -> Bool {
        var address = base, length: vm_size_t = 0
        var info = vm_region_basic_info_data_64_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<Int32>.size)
        var object: mach_port_t = 0
        defer { if object != 0 { mach_port_deallocate(mach_task_self_, object) } }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                vm_region_64(mach_task_self_, &address, &length, VM_REGION_BASIC_INFO_64, $0, &count, &object)
            }
        }
        return result == KERN_SUCCESS && address == base && length == size && size != 0
            && info.protection == VM_PROT_NONE && info.shared == 0
    }
    #endif

    // An equal-size split can keep the entire lower run available for FEX.
    // Restrict this tie-break to the measured layout. All ordinary A/B fit
    // checks still apply, including alignment and the minimum size for B.
    static func phantomLayout(steamID: Int?, imageBytes: UInt, requested: Int) -> Bool {
        steamID == phantomID && imageBytes == UInt(phantomWindow) << 20 && requested == phantomMain << 20
    }

    static func preferUpperPair(steamID: Int?, imageBytes: UInt, requested: Int,
                                single: UInt, below: Bool) -> Bool {
        phantomLayout(steamID: steamID, imageBytes: imageBytes, requested: requested)
            && below && single == UInt(requested)
    }

    // Do not consume a 240 MiB lead in full if a 280 MiB run follows the
    // stack. 176 + 272 keeps a larger contiguous block than 240 + 208,
    // at the same total cost. Leave a good lead or a single run alone.
    static func phantomTail(lead: Int, following: Int) -> Int? {
        guard lead < phantomMain, following < phantomMain else { return nil }
        if lead >= phantomLarge, following >= phantomSmall { return phantomSmall }
        if lead >= phantomSmall, following >= phantomLarge { return phantomLarge }
        return nil
    }

    // Inspect the allocator's live census after returning the lease. Only
    // the run that begins at the end of the PE may serve as the short lead.
    static func phantomLargeTail(above: UInt, ceiling: UInt,
                                 runs: [(base: UInt, size: UInt)]) -> Bool {
        guard above < ceiling, ceiling - above == UInt(1024 - phantomWindow) << 20 else { return false }
        var lead = 0, following = 0, end = above
        for run in runs where run.base >= above && run.base < ceiling {
            guard run.base >= end, run.size > 0, run.size <= ceiling - run.base else { return false }
            end = run.base + run.size
            let size = Int(run.size >> 20)
            if run.base == above { lead = size }
            else { following = max(following, size) }
        }
        return phantomTail(lead: lead, following: following) == phantomLarge
    }

    private static func assignments(_ text: String) -> [String: Substring] {
        let space = CharacterSet.whitespaces.union(.init(charactersIn: "\u{FEFF}"))
        var result: [String: Substring] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: space)
            result[key] = line[line.index(after: separator)...]
        }
        return result
    }

    private static func controlsPool(_ key: String) -> Bool {
        // Retry changes the attempt count only. Auto-tune may add it after
        // a failed placement. It must not displace the main or FEX pools.
        if key == "pool-split-retry" { return false }
        return key == "pool" || key.hasPrefix("pool-") || key.hasPrefix("exe-window")
            || key == "env.BCD_WK_EARLY_MIB" || key == "env.MADEIRA_NO_EXE_WINDOW"
    }

    private static func fileSettings(_ url: URL?) -> (values: [String: Substring], mergedBytes: Int)? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return ([:], 0) }
        do {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let size = info[.size] as? NSNumber, size.uint64Value <= 65_536 else { return nil }
            // Use the writer's URL decoder. BOM handling can differ across Foundation versions.
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text.utf8.count <= 65_536 else { return nil }
            // MadeiraConfig.applyGame appends the profile after this separator.
            let header = "# BCD: the game's own file (\(url.lastPathComponent)), after the lines above so it wins\n"
            let suffix = header.utf8.count + text.utf8.count + (text.isEmpty || text.hasSuffix("\n") ? 0 : 1)
            return (assignments(text), suffix)
        } catch { return nil }
    }

    static func permitsDefaults(_ url: URL) -> Bool {
        fileSettings(url)?.values.keys.contains(where: controlsPool) == false
    }

    private static func adding(_ optional: [String], to text: String?, defaults: [String] = [],
                               mergedBytes: Int, previewAllDefaults: Bool) -> String? {
        // The native reader reserves one byte for NUL. Include each LF and
        // the profile appended by applyGame. Preflight needs the full cost.
        var lines = defaults
        let prefix = text.map { $0.utf8.count + 1 } ?? 0
        var used = lines.reduce(prefix + mergedBytes) { $0 + $1.utf8.count + 1 }
        for option in optional {
            let bytes = option.utf8.count + 1
            guard previewAllDefaults || used + bytes <= 65_535 else { continue }
            lines.append(option)
            used += bytes
        }
        guard !lines.isEmpty else { return text }
        return (text.map { $0 + "\n" } ?? "") + lines.joined(separator: "\n")
    }

    private static func dockDefaults(_ id: Int, specified: Set<String>) -> [String] {
        var lines: [String] = []
        switch id {
        case stellarBladeID:
            // The 336 MiB single run ran out loading Steam. Keep the PE
            // window intact, combine the upper runs and prefer C for FEX.
            // With the stock headroom a second 128 MiB code allocation
            // crowded out later image loads even with 664 MiB above.
            if !specified.contains(where: controlsPool) {
                lines = ["pool-split = 1", "pool-above-window = 1", "pool-page-fit = 1"]
                if !specified.contains("pool-split-retry") { lines.append("pool-split-retry = 1") }
                lines += ["pool-low = 1", "pool-low-margin = \(margin)"]
                if !specified.contains("env.MADEIRA_POOL_HEAD_RESERVE_MB") {
                    lines.append("env.MADEIRA_POOL_HEAD_RESERVE_MB = 144")
                }
            }
            if specified.isDisjoint(with: ["env.MADEIRA_X64_IMAGE_NOCOPY", "env.MADEIRA_X64_IMAGE_NOCOPY_AUTO"]) {
                lines.append("env.MADEIRA_X64_IMAGE_NOCOPY = 1")
            }
            // The split alone gets past SteamAPI but leaves a startup
            // fail-fast. Preserve guest registers and refresh translated code.
            for key in ["env.MADEIRA_KUSER_KEEP_REGS", "env.MADEIRA_ANON_STORE_FLUSH"]
                where !specified.contains(key) { lines.append(key + " = 1") }
            // Both game processes exit with status 0, but Wine keeps an
            // empty desktop open. Wait for the Dock host to finish as well.
            if !specified.contains("env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT") {
                lines.append("env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1")
            }
            // Compile the object stage separately for the DXIL point-light
            // and voxelization pipelines. Otherwise their draws are dropped.
            if !specified.contains("dxil-gs-object-library") {
                lines.append("dxil-gs-object-library = 1")
            }
            // The bundled PlayStation PC SDK imports both libraries. A
            // pre-existing opt-in list (including an empty one) is the
            // player's choice, even if it does not include these modules.
            if !specified.contains("env.MADEIRA_OPTIN_DLLS") {
                lines.append("env.MADEIRA_OPTIN_DLLS = tbs,ntdsapi")
            }
            // The opening beach changes opacity from frame to frame with
            // 64-byte starts. Ask for 16 and let Metal enforce its minimum
            // for each format. Preserve explicit view policies.
            if specified.isDisjoint(with: ["typed-view-align", "typed-view-exact",
                                            "typed-view-shadow", "typed-view-unlocked"]) {
                lines.append("typed-view-align = 16")
            }
        case kingdomComeID:
            // Keep the split layout together. A 608 MiB pool ran out of code
            // space after entering the open world on the iPad mini.
            if !specified.contains(where: controlsPool) {
                lines = ["pool = 768", "pool-above-window = 1", "pool-split = 1"]
                if !specified.contains("pool-split-retry") { lines.append("pool-split-retry = 1") }
                lines.append("pool-page-fit = 1")
            }
            // DeformCS can fault in the barrier-driven path, leaving subsequent
            // frames without skinned meshes. Keep ordering local to this game.
            if !specified.contains("fence-chain") { lines.append("fence-chain = 1") }
            if specified.isDisjoint(with: ["d3d12-upload-latch", "env.MADEIRA_D3D12_UPLOAD_LATCH"]) {
                lines.append("d3d12-upload-latch = 1")
            }
            if specified.isDisjoint(with: ["d3d12-motion-tiles", "env.MADEIRA_D3D12_MOTION_TILES"]) {
                lines.append("d3d12-motion-tiles = 1")
            }
        default: break
        }
        return lines
    }

    static func settings(_ text: String?, steamID: Int?, active: URL?, global: URL?,
                         dockGame: Int? = nil, previewAllDefaults: Bool = false) -> String? {
        if let steamID, steamID == dockGame, steamID == kingdomComeID || steamID == stellarBladeID {
            guard let profile = fileSettings(active), let general = fileSettings(global) else { return text }
            let specified = Set(assignments(text ?? "").keys).union(profile.values.keys).union(general.values.keys)
            let lines = dockDefaults(steamID, specified: specified)
            guard !lines.isEmpty else { return text }
            let prefix = text.map { $0 + "\n" } ?? ""
            let proposed = prefix + lines.joined(separator: "\n")
            guard previewAllDefaults || proposed.utf8.count + 1 + profile.mergedBytes <= 65_535 else { return text }
            return proposed
        }
        if (steamID == phantomID || steamID == gtaEnhancedID), dockGame == steamID {
            guard let profile = fileSettings(active), let general = fileSettings(global) else { return text }
            let launch = assignments(text ?? "")
            let specified = Set(launch.keys).union(profile.values.keys).union(general.values.keys)
            if steamID == gtaEnhancedID {
                let layout = "env.MADEIRA_SC_PA_POOLS"
                let value = profile.values[layout] ?? launch[layout] ?? general.values[layout]
                guard value?.trimmingCharacters(in: .whitespaces) == "2" else { return text }
                var options = [String]()
                // Preserve the 8 MiB user stacks. Under address pressure, let
                // eligible kernel and emulator stacks use the OS fallback.
                if !specified.contains("env.MADEIRA_THREAD_STACK_SPILL") {
                    options.append("env.MADEIRA_THREAD_STACK_SPILL = 1")
                }
                // The JIT census can include part of the image when the
                // initial executable window reservation fails.
                if specified.isDisjoint(with: ["pool-window-cut", "env.MADEIRA_NO_EXE_WINDOW", "exe-window-mb"]) {
                    options.append("pool-window-cut = 1")
                }
                return adding(options, to: text, mergedBytes: profile.mergedBytes,
                              previewAllDefaults: previewAllDefaults)
            }
            // Stock auto-tune and per-game options may already set individual
            // switches. Do not append a second value, even for an empty key.
            // PBZ's voxelization shaders require the specialized vertex entry
            // to be linked as an object library with the geometry stage.
            // PBZ prepares tens of thousands of pipelines before the menu.
            // Keep reloadable stages on disk until the first draw or dispatch.
            // PBZ also leaves the Dock desktop open after Quit. The clean-exit
            // rule waits for both the game process table and the Steam host.
            let defaults = ["env.MADEIRA_KUSER_KEEP_REGS", "env.MADEIRA_ANON_STORE_FLUSH",
                            "env.MADEIRA_VCRT_ARM64_KEY", "env.MADEIRA_X64_IMAGE_NOCOPY",
                            "dxil-gs-object-library", "pso-lazy-libs", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"]
            var lines = defaults.filter { !specified.contains($0) }.map { $0 + " = 1" }
            // A zero GPU duration makes the startup benchmark increase its
            // workload until the GameThread can no longer finish within its budget.
            if !specified.contains("query-timestamps") { lines.append("query-timestamps = 2") }
            if !specified.contains(where: controlsPool) {
                lines.append(poolConfig(phantomMain))
                if !specified.contains("pool-split-retry") { lines.append("pool-split-retry = 1") }
                for key in ["env.MADEIRA_POOL_LOW_IMAGES", "env.MADEIRA_POOL_RECYCLE_IMAGES"]
                    where !specified.contains(key) { lines.append(key + " = 1") }
            }
            var optional = [String]()
            // PFV-1A causes a yellow cast and missing shadows in PBZ's bamboo grove.
            // Keep the base render-target compression policy and respect explicit overrides.
            if !specified.contains("d3d12-pfv-1a"), !specified.contains("env.MADEIRA_D3D12_PFV_1A") {
                optional.append("d3d12-pfv-1a = 0")
            }
            // Dual sessions offer XeSS as well as NGX. The game chooses later,
            // after compute pipelines have captured their declared bindings.
            // A saved preference or an overridden plan cannot establish the route.
            let mode = profile.values["bcd-fx-mode"] ?? launch["bcd-fx-mode"] ?? general.values["bcd-fx-mode"]
            if !specified.contains("xess-psv"), mode?.trimmingCharacters(in: .whitespaces) != "off",
               profile.values["bcd-fx-backend"] == nil, profile.values["bcd-fx-plan"] == nil,
               let backend = launch["bcd-fx-backend"]?.trimmingCharacters(in: .whitespaces),
               backend == "xess" || backend == "dual",
               validXeSSPlan(launch["bcd-fx-plan"]) {
                optional.append("xess-psv = 1")
            }
            // PBZ hit effects repeat across the screen when a shader reads
            // from the aligned buffer base instead of the view's first element.
            // Let the runtime probe the GPU and keep explicit view policies.
            if specified.isDisjoint(with: ["typed-view-exact", "typed-view-align",
                                            "typed-view-shadow", "typed-view-unlocked"]) {
                optional.append("typed-view-exact = 1")
            }
            return adding(optional, to: text, defaults: lines, mergedBytes: profile.mergedBytes,
                          previewAllDefaults: previewAllDefaults)
        }
        guard steamID == 2358720, !assignments(text ?? "").keys.contains(where: controlsPool) else { return text }
        let reply = NSMutableDictionary(dictionary: ["query": true])
        NotificationCenter.default.post(name: handoff, object: reply)
        guard reply["default"] as? Bool == true,
              active.map(permitsDefaults) ?? true, global.map(permitsDefaults) ?? true else { return text }
        return (text.map { $0 + "\n" } ?? "") + baseConfig
    }

    // This policy also builds in the early launcher without the FX module.
    // Match the six dimensions and per-stage bounds of bcd_fx_plan_locked.
    private static func validXeSSPlan(_ raw: Substring?) -> Bool {
        guard let text = raw?.trimmingCharacters(in: .whitespaces), text.utf8.count <= 29 else { return false }
        let fields = text.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 6 else { return false }
        var sizes: [Int] = []
        for field in fields {
            guard (1...4).contains(field.utf8.count),
                  field.utf8.allSatisfy({ (48...57).contains($0) }), let size = Int(field) else { return false }
            sizes.append(size)
        }
        guard sizes[0] >= 256, sizes[1] >= 160, sizes[4] <= 8192, sizes[5] <= 8192 else { return false }
        for i in 0..<4 where sizes[i + 2] < sizes[i] || sizes[i + 2] > 2 * sizes[i] {
            return false
        }
        return true
    }

    // The constructor reserves the 128 MiB executable window and a 16 MiB
    // multiple beside it. 704 + 4 and 736 - 28 both reach the same boundary.
    static func upper(held: Int, extra: Int, top: Int, allowPair: Bool) -> Int? {
        guard held == window else { return nil }
        if top >= main { return main }
        guard allowPair, extra >= prefix, top >= suffix else { return nil }
        return suffix
    }

    /// Consider the narrow first run only after the matching lease was handed
    /// back. The consumer must use the fresh census, never the UI's estimate.
    /// The middle gap is never included in either allocation.
    static func pair(above: UInt, ceiling: UInt, runs: [(base: UInt, size: UInt)]) -> Bool {
        let m = UInt(1) << 20
        guard above < ceiling, ceiling - above >= UInt(main) * m else { return false }
        var head = false, tail = false, end = above
        for run in runs {
            guard (run.base > end || (end == above && run.base == above)), run.base < ceiling, run.size > 0,
                  run.size <= ceiling - run.base else { return false }
            end = run.base + run.size
            if run.size >= UInt(main) * m { return false } // prefer one full run
            if run.base == above {
                head = run.size >= UInt(prefix) * m
            } else if run.base > above + UInt(prefix) * m, run.size >= UInt(suffix) * m {
                tail = true
            }
        }
        return head && tail
    }

    /// The launcher ships in a separate framework. Posting is synchronous,
    /// in-process, and happens once before *any* title takes its pool.
    /// Only a successful release can opt the allocator into the split plan.
    static func handBack() -> (split: Bool, phantomLargeTail: Bool) {
        let receipt = NSMutableDictionary()
        NotificationCenter.default.post(name: handoff, object: receipt)
        return (receipt["split"] as? Bool == true, receipt["phantomLargeTail"] as? Bool == true)
    }
}
