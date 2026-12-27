// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

enum DeckTuneLive {
    static let changed = Notification.Name("GLaDiOS.performance.changed")

    // Main-thread launch hooks only. The launch entry includes the temporary
    // FX plan, while Library.begin receives the original library entry.
    private static var pending: (entry: LibraryEntry, plan: DeckTuneStore.Preparation, text: String?)?
    static var preparationID: UUID? { pending?.plan.run.id }

    static func preparedOverlay(_ id: UUID?) -> (entry: LibraryEntry, text: String)? {
        guard let pending, pending.plan.run.id == id, let text = pending.text else { return nil }
        return (pending.entry, text)
    }

    private static var usingLaunchFile: Bool {
        guard let active = getenv("MADEIRA_CFG_GAME"), let file = AutoTune.launchURL else { return false }
        return String(cString: active) == file.path
    }

    private static func stillExported(_ text: String?) -> Bool {
        guard let text, usingLaunchFile, let url = AutoTune.launchURL,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: nativeLimit + 1) else { return false }
        return data.elementsEqual(text.utf8)
    }

    static func clearPreparation(for entry: LibraryEntry) {
        pending = nil
        // applyExtras normally already did this. Never inherit a previous
        // trial on a retry that has no layer or cannot write its launch file.
        guard usingLaunchFile else { return }
        let profile = GameProfile(windowsPath: entry.windowsPath)
        if let url = profile.url, !profile.values.isEmpty {
            setenv("MADEIRA_CFG_GAME", url.path, 1)
        } else {
            unsetenv("MADEIRA_CFG_GAME")
        }
    }

    static func stage(_ plan: DeckTuneStore.Preparation?, for entry: LibraryEntry, text: String? = nil) {
        pending = plan.map { (entry, $0, $0.run.applied.isEmpty ? nil : text) }
    }

    static func cancelPreparation(path: String, id: UUID?) {
        guard let pending, pending.entry.windowsPath == path, pending.plan.run.id == id else { return }
        self.pending = nil
        if usingLaunchFile { unsetenv("MADEIRA_CFG_GAME") }
    }

    static func begin(_ entry: LibraryEntry, allow: Bool) -> DeckTuneRun? {
        guard let launch = pending else { return nil }
        pending = nil
        let overlay = !launch.plan.run.applied.isEmpty
        let matches = launch.entry.windowsPath == entry.windowsPath
        // A config edit while waiting for the asynchronous Dock handoff
        // need not change the performance sidecar or the temporary file.
        func stillCurrent() -> Bool {
            guard let request = launch.plan.run.fex else { return true }
            guard !fexKeys(in: entry.gameConfigText ?? "").contains(request.option.key),
                  let checked = prepare(launch.entry, state: AutoTune.state(entry.windowsPath),
                                        blockedKeys: AutoTune.userKeys(launch.entry)) else { return false }
            return checked.run.profile == launch.plan.run.profile && checked.run.fex == request
        }
        if allow, matches, !overlay || stillExported(launch.text), stillCurrent() {
            do { return try launch.plan.begin() }
            catch { LogStore.shared.log("[autotune] performance record changed or could not be saved", level: .error) }
        }
        // A changed revision or failed save must also withdraw the actual
        // experimental settings before the launch worker reads the file.
        if overlay && usingLaunchFile {
            clearPreparation(for: entry)
            if matches { AutoTune.exportLayer(for: launch.entry, measure: false) }
        }
        return nil
    }

    // The native reader reserves one byte of MADEIRA_CFG_MAX for NUL.
    static let nativeLimit = 64 * 1024 - 1

    /// Use applyGame's writer, including the separator and both filenames.
    static func launchConfig(_ profile: String, at url: URL, launch: String?) -> String {
        guard let launch, !MadeiraConfig.parse(launch).isEmpty else { return profile }
        return MadeiraConfig.mergedGame(launch, profile: profile, url: url)
    }

    static func store(_ path: String) -> DeckTuneStore? {
        GameProfile(windowsPath: path).url.map {
            DeckTuneStore(url: $0.deletingPathExtension().appendingPathExtension("performance.json"))
        }
    }

    static func eligible(_ entry: LibraryEntry) -> Bool {
        let id = entry.id.uuidString
        let exe = entry.launchWindowsPath.split { $0 == "\\" || $0 == "/" }.last?.lowercased()
        if let exe, ["setup.exe", "install.exe", "uninstall.exe", "msiexec.exe"].contains(exe) { return false }
        return AutoTune.eligible(entry) && !AutoTune.isNoGame(entry.launchWindowsPath)
            && !BCDSteamDesktopLive.isSession(entry)
            && !BCDLauncherSpec.all.contains {
                $0.setupEntryID.caseInsensitiveCompare(id) == .orderedSame ||
                    $0.entryID.caseInsensitiveCompare(id) == .orderedSame
            }
    }

    static func waitingForRepair(_ state: AutoTuneState) -> Bool {
        state.candidate != nil || !["ok", "found", "baseline"].contains(state.status)
    }

    // WineProcessBridge splits on every newline and trims the name after
    // "env.". Keep these aliases out of trials even when the settings UI
    // parses the assignment differently (for example a CR-only config).
    private static func fexKeys(in text: String) -> Set<String> {
        var keys = Set<String>()
        for raw in MadeiraConfig.profileBody(text).components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.prefix(4).lowercased() == "env.", let eq = line.firstIndex(of: "=") else { continue }
            let name = line[..<eq].dropFirst(4).trimmingCharacters(in: .whitespaces)
            let key = "env." + name.uppercased()
            if DeckFEXOptions.keys.contains(key) { keys.insert(key) }
        }
        return keys
    }

    private static func protectedFEXKeys(_ entry: LibraryEntry, state: AutoTuneState) -> Set<String> {
        var keys = DeckFEXOptions.inheritedKeys
        keys.formUnion(fexKeys(in: entry.gameConfigText ?? ""))
        keys.formUnion(fexKeys(in: GameProfile(windowsPath: entry.windowsPath).text))
        for line in state.layerLines { keys.formUnion(fexKeys(in: line)) }
        if MadeiraConfig.present {
            guard let url = MadeiraConfig.url, let data = try? Data(contentsOf: url) else { return DeckFEXOptions.keys }
            keys.formUnion(fexKeys(in: String(decoding: data, as: UTF8.self)))
        }
        return keys
    }

    // An inherited sibling switch can change between the control and a
    // later trial. Remember its effective setting only in the experiment.
    private static let inheritedFEX: UInt64? = {
        let keys = DeckFEXOptions.inheritedKeys
        guard !keys.isEmpty else { return nil }
        let states = keys.sorted().map { $0 + (DeckFEXOptions.inheritedEnabledKeys.contains($0) ? "=1" : "=0") }
        return LibraryPrefs.stableHash(states.joined(separator: "\n"))
    }()

    private static func translator(_ entry: LibraryEntry, state: AutoTuneState,
                                   keys: Set<String> = []) -> DeckTuneFEX.Context? {
        #if targetEnvironment(simulator)
        return nil
        #else
        return DeckTuneFEX.Context(build: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String,
                                   series: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String,
                                   bits: entry.bits, keys: keys.union(protectedFEXKeys(entry, state: state)),
                                   inherited: inheritedFEX)
        #endif
    }

    static func fexChoices(_ entry: LibraryEntry) -> DeckTuneFEX.Context? {
        guard eligible(entry) else { return nil }
        let state = AutoTune.state(entry.windowsPath)
        guard !waitingForRepair(state) else { return nil }
        return translator(entry, state: state)
    }

    static func prepare(_ entry: LibraryEntry, state: AutoTuneState, blockedKeys: Set<String>) -> DeckTuneStore.Preparation? {
        let path = entry.windowsPath
        guard eligible(entry), let file = store(path), !AutoTune.analysisPending(path) else { return nil }
        let process = ProcessInfo.processInfo
        let global = MadeiraConfig.all()
        // The launch entry already contains this session's FX and Steam
        // choices. Persist only a digest, never arguments or arbitrary values.
        let context = [
            Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            Bundle.main.object(forInfoDictionaryKey: "IDeckBuild") as? String ?? "",
            String(process.physicalMemory),
            process.operatingSystemVersionString, AutoTune.fingerprint(entry),
            entry.launchWindowsPath, entry.programArguments, entry.launchMode ?? "",
            entry.steamStart ?? "", entry.steamMetadataInstall ?? "", entry.workingDirectory ?? "",
            String(entry.steamLaunchOption ?? -1), entry.resolution, String(entry.fpsMode),
            String(entry.cpuCount ?? 0), String(entry.anisotropyLimit ?? 0),
            String(describing: entry.fastSync), String(describing: entry.semaphoreFastPath),
            String(describing: entry.reportNVIDIA), String(describing: entry.avx),
            String(describing: entry.frameGeneration), String(entry.reducedX87),
            state.kept.sorted().joined(separator: "\n"),
            global.keys.sorted().map { $0 + "=" + (global[$0] ?? "") }.joined(separator: "\n")
        ]
        let digest = LibraryPrefs.stableHash(context.map { "\($0.utf8.count)#" + $0 }.joined())
        // Include the recommended file even when a compatibility rule may
        // raise a listed value. Performance experiments never do so.
        var keys = blockedKeys
        keys.formUnion(global.keys)
        keys.formUnion(MadeiraConfig.parse(GameProfile(windowsPath: path).text).keys)
        keys.formUnion(state.layerLines.map(AutoTuneRules.key))
        let profile = DeckTuneProfile(fingerprint: String(digest, radix: 16), resolution: entry.resolution,
                                      bits: entry.bits, processors: process.processorCount, api: entry.graphicsAPI,
                                      keys: keys, cpuOverride: entry.cpuCount != nil)
        let repair = waitingForRepair(state)
        var blocked: String?
        if process.isLowPowerModeEnabled { blocked = "启动时处于低电量模式，未加载性能设置。" }
        if process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            blocked = "启动时设备温度较高，未加载性能设置。"
        }
        do {
            return try file.prepare(profile, ask: AutoTuneAsk.on, repair: repair, blocked: blocked,
                                    translator: translator(entry, state: state, keys: keys))
        } catch {
            LogStore.shared.log("[autotune] performance record unavailable; no performance settings exported", level: .error)
            return nil
        }
    }

    static func cancel(_ run: DeckTuneRun?, path: String, lostLog: Bool = false) {
        guard let run, let file = store(path) else { return }
        do {
            try file.cancel(run.id, lostLog: lostLog)
            DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
        } catch {
            LogStore.shared.log("[autotune] unable to cancel performance trial", level: .error)
        }
    }

    static func finish(_ ticket: DeckTuneRun?, path: String, sample: DeckTuneSample?,
                       report: AutoTuneReport, compatible: Bool, counts: ArraySlice<Int>) -> DeckTuneEvent? {
        guard var run = ticket, let file = store(path), AutoTune.enabled, AutoTune.isOn(path) else { return nil }
        let verified = run.check(counts)
        do {
            let event = try file.finish(run, sample: sample, played: report.played, compatible: compatible,
                                        verified: verified)
            if let event {
                LogStore.shared.log("[autotune] performance \(event.result.rawValue) trial=\(run.fex?.option.rawValue ?? run.trial?.rawValue ?? "-") verified=\(verified)")
                DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
            }
            return event
        } catch {
            LogStore.shared.log("[autotune] unable to save performance result", level: .error)
            return nil
        }
    }
}
#endif
