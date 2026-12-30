// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

enum DeckTuneLive {
    static let changed = Notification.Name("GLaDiOS.performance.changed")

    // Main-thread launch hooks only. The launch entry includes the temporary
    // FX plan, while Library.begin receives the original library entry.
    private static var pending: (entry: LibraryEntry, plan: DeckTuneStore.Preparation, text: String?,
                                 researchFiles: String?, expectedExport: String?)?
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

    private static func researchDigest(_ global: Data, _ gameText: String) -> String {
        let keys = DeckFEXOptions.tuningKeys
        let game = MadeiraConfig.FEXOverrides(Data(gameText.utf8), keys: keys)
        return digest([MadeiraConfig.FEXOverrides(global, keys: keys), game].map { source in
            let values = source.finalValues
            return digest(values.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] })
        })
    }

    private static var researchGlobal: Data {
        MadeiraConfig.url.flatMap { try? Data(contentsOf: $0) } ?? Data()
    }

    private static func researchFiles(_ path: String) -> String? {
        guard !DeckFEXOptions.tuningKeys.isEmpty else { return nil }
        return researchDigest(researchGlobal, GameProfile(windowsPath: path).text)
    }

    private static func exportDigest(_ env: [String: String]) -> String {
        let keys = DeckFEXOptions.tuningKeys
        let values = env.filter { keys.contains("env." + $0.key.uppercased()) }
        // Alias matching suppresses defaults, while Wine's lock check
        // distinguishes spellings and only strips ASCII spaces.
        let locks = (env["MADEIRA_ENV_LOCKED"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ")) }
            .filter { keys.contains("env." + $0.trimmingCharacters(in: .whitespaces).uppercased()) }
        return digest([digest(values.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }), digest(locks.sorted())])
    }

    private static var researchEnvironment: [String: String] {
        var env = DeckFEXOptions.tuningEnvironment
        env["MADEIRA_ENV_LOCKED"] = ProcessInfo.processInfo.environment["MADEIRA_ENV_LOCKED"]
        return env
    }

    private static func expectedDigest(_ global: Data, _ game: String) -> String {
        let lock = "MADEIRA_ENV_LOCKED"
        var env = researchEnvironment
        let keys = DeckFEXOptions.tuningKeys.union(["env." + lock])
        // The native writer checks exact names, trimming only ASCII spaces.
        // The later default selector also respects case aliases.
        for file in [global, Data(game.utf8)] {
            for item in MadeiraConfig.FEXOverrides(file, keys: keys).settings {
                let name = String(item.key.dropFirst(4))
                let locked = (env[lock] ?? "").split(separator: ",").contains {
                    $0.trimmingCharacters(in: CharacterSet(charactersIn: " ")) == name
                }
                if !locked { env[name] = item.value }
            }
        }
        for control in DeckFEXOptions.missingDefaults("1", env: env) { env[control.name] = "1" }
        return exportDigest(env)
    }

    static func stage(_ plan: DeckTuneStore.Preparation?, for entry: LibraryEntry, text: String? = nil,
                      savedProfile: String? = nil) {
        guard let plan else { pending = nil; return }
        var files: String?, expected: String?
        if !DeckFEXOptions.tuningKeys.isEmpty {
            let global = researchGlobal
            let saved = savedProfile ?? GameProfile(windowsPath: entry.windowsPath).text
            files = researchDigest(global, saved)
            // Wine sees the entry followed by the selected file. Compare
            // only the final settings, ignoring headers and unrelated lines.
            let launch = MadeiraConfig.launchText(entry.gameConfigText, fexKeys: DeckFEXOptions.configurationKeys)
            let game = [launch, text ?? saved].compactMap { $0 }.map(MadeiraConfig.profileBody).joined(separator: "\n")
            expected = expectedDigest(global, game)
        }
        pending = (entry, plan, plan.run.applied.isEmpty ? nil : text, files, expected)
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
            // Even an ordinary performance overlay can inherit research
            // settings. Do not score it against a changed saved profile.
            if let expected = launch.researchFiles, researchFiles(entry.windowsPath) != expected { return false }
            guard let request = launch.plan.run.fex else { return true }
            // A fresh library entry can have changed during Dock handoff.
            // Preserve transient FX choices unless an FEX assignment changed.
            let changed = Settings(entry.gameConfigText ?? "").values != Settings(launch.entry.gameConfigText ?? "").values
            let live = changed ? entry : launch.entry
            guard let checked = prepare(live, state: AutoTune.state(entry.windowsPath),
                                        blockedKeys: AutoTune.userKeys(live)) else { return false }
            if checked.run.fex != request {
                do { try launch.plan.withdrawChangedExperiment(checked) }
                catch { LogStore.shared.log("[autotune] stale performance revision", level: .error) }
                return false
            }
            return checked.run.profile == launch.plan.run.profile
        }
        if allow, matches, !overlay || stillExported(launch.text), stillCurrent() {
            do {
                var run = try launch.plan.begin()
                run.researchFiles = launch.researchFiles
                if let expected = launch.expectedExport {
                    DeckFEXOptions.trialReader.start(run.id) { exportDigest($0) == expected }
                }
                return run
            }
            catch { LogStore.shared.log("[autotune] performance record changed or could not be saved", level: .error) }
        }
        // A changed revision or failed save must also withdraw the actual
        // experimental settings before the launch worker reads the file.
        if overlay && usingLaunchFile {
            clearPreparation(for: entry)
            if matches { AutoTune.exportLayer(for: launch.plan.run.fex == nil ? launch.entry : entry, measure: false) }
        }
        return nil
    }

    // The native reader reserves one byte of MADEIRA_CFG_MAX for NUL.
    static let nativeLimit = 64 * 1024 - 1

    /// Use applyGame's writer, including the separator and both filenames.
    static func launchConfig(_ profile: String, at url: URL, launch: String?) -> String {
        guard let launch = MadeiraConfig.launchText(launch, fexKeys: DeckFEXOptions.configurationKeys),
              !MadeiraConfig.parse(launch).isEmpty else { return profile }
        return MadeiraConfig.mergedGame(launch, profile: profile, url: url)
    }

    static func store(_ path: String) -> DeckTuneStore? {
        GameProfile(windowsPath: path).url.map {
            DeckTuneStore(url: $0.deletingPathExtension().appendingPathExtension("performance.json"),
                          translatorIdentity: translatorIdentity)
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

    // The settings catalog can also contain switches for research builds.
    // Only the reviewed manual options participate in a standard trial.
    private static let manualKeys = Set(DeckTuneFEX.allCases.map(\.key))

    // Mirror WineProcessBridge's newline set and whitespace around the name
    // after "env.". Case aliases block selection but cannot replace an exact
    // environment variable when the module calls getenv.
    private struct Settings {
        var values: [String: DeckTuneFEX.Setting] = [:]
        var other: [String] = []

        init(_ text: String) {
            for raw in MadeiraConfig.profileBody(text).components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
                let name = line[..<eq].dropFirst(4).trimmingCharacters(in: .whitespaces)
                let key = "env." + name.uppercased()
                guard line.prefix(4).lowercased() == "env.", manualKeys.contains(key) else {
                    other.append(line)
                    continue
                }
                let exact = line.hasPrefix("env.") && name == name.uppercased()
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                values[exact ? key : key.lowercased()] = DeckTuneFEX.Setting(value)
            }
        }
    }

    // The global native reader falls back to Latin-1 on individual invalid
    // lines. In particular, byte 0x85 can be a newline in such a line.
    private static func globalText(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        return data.split(separator: 10, omittingEmptySubsequences: false).map {
            String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) ?? ""
        }.joined(separator: "\n")
    }

    private static func snapshot(_ entry: LibraryEntry, _ state: AutoTuneState,
                                 profile: DeckTuneProfile?) -> DeckTuneFEX.Snapshot? {
        let path = entry.windowsPath
        let data: Data
        if MadeiraConfig.present {
            guard let url = MadeiraConfig.url, let bytes = try? Data(contentsOf: url) else { return nil }
            data = bytes
        } else { data = Data() }
        let global = Settings(globalText(data))
        let launch = Settings(entry.gameConfigText ?? "")
        let savedText = GameProfile(windowsPath: path).text
        let game = Settings(savedText)
        let layer = AutoTuneAsk.layer(state, path)
        let blocked = layer.isEmpty ? [] : AutoTune.userKeys(entry)
        let repair = Settings(layer.filter { !blocked.contains(AutoTuneRules.key($0)) }.joined(separator: "\n"))

        var result = DeckTuneFEX.Snapshot()
        for key in manualKeys {
            if let value = DeckFEXOptions.inheritedSetting(String(key.dropFirst("env.".count))) {
                result.settings[key] = DeckTuneFEX.Setting(value)
            }
        }
        // applyGame writes the launch entry before AutoTune's temporary layer,
        // which in turn puts the game's own file last. Last assignment wins.
        for source in [global, launch, repair, game] {
            result.settings.merge(source.values) { _, last in last }
        }
        // Keep both fingerprints private to the manual experiment. Neither
        // changes the ordinary profile format or persists game arguments.
        let prefs = [String(LibraryPrefs.avx(path)), String(LibraryPrefs.wineVCRT(path)), String(LibraryPrefs.nvidia(path))]
        let groups = [global.other, launch.other, repair.other, game.other, prefs]
        let projected = groups.map { digest($0) }.joined(separator: "/")
        result.background = fingerprint(entry, configuration: projected, kept: [], global: [:])
        result.original = profile?.fingerprint ?? fingerprint(entry,
            configuration: AutoTune.fingerprint(entry, savedText: savedText), kept: state.kept,
            global: MadeiraConfig.parse(String(decoding: data, as: UTF8.self)))
        return result
    }

    private static func translator(_ entry: LibraryEntry, state: AutoTuneState,
                                   keys: Set<String> = [], profile: DeckTuneProfile? = nil) -> DeckTuneFEX.Context? {
        #if targetEnvironment(simulator)
        return nil
        #else
        return DeckTuneFEX.Context(build: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String,
                                   series: Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String,
                                   bits: entry.bits, keys: keys.union(DeckFEXOptions.inheritedKeys.intersection(manualKeys)),
                                   translatorIdentity: translatorIdentity,
                                   snapshot: snapshot(entry, state, profile: profile))
        #endif
    }

    static func fexChoices(_ entry: LibraryEntry) -> DeckTuneFEX.Context? {
        guard eligible(entry) else { return nil }
        let state = AutoTune.state(entry.windowsPath)
        guard !waitingForRepair(state) else { return nil }
        return translator(entry, state: state)
    }

    private static func digest(_ values: [String]) -> String {
        String(LibraryPrefs.stableHash(values.map { "\($0.utf8.count)#" + $0 }.joined()), radix: 16)
    }

    static let translatorIdentity = digest([
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
        Bundle.main.object(forInfoDictionaryKey: "IDeckBuild") as? String ?? ""
    ] + DeckFEXOptions.tuningContext)

    private static func fingerprint(_ entry: LibraryEntry, configuration: String,
                                    kept: [String], global: [String: String]) -> String {
        let process = ProcessInfo.processInfo
        // The launch entry already contains this session's FX and Steam
        // choices. Persist only a digest, never arguments or arbitrary values.
        let context = [
            translatorIdentity,
            String(process.physicalMemory),
            process.operatingSystemVersionString, configuration,
            entry.launchWindowsPath, entry.programArguments, entry.launchMode ?? "",
            entry.steamStart ?? "", entry.steamMetadataInstall ?? "", entry.workingDirectory ?? "",
            String(entry.steamLaunchOption ?? -1), entry.resolution, String(entry.fpsMode),
            String(entry.cpuCount ?? 0), String(entry.anisotropyLimit ?? 0),
            String(describing: entry.fastSync), String(describing: entry.semaphoreFastPath),
            String(describing: entry.reportNVIDIA), String(describing: entry.avx),
            String(describing: entry.frameGeneration), String(entry.reducedX87),
            kept.sorted().joined(separator: "\n"),
            global.keys.sorted().map { $0 + "=" + (global[$0] ?? "") }.joined(separator: "\n")
        ]
        // Bind both ordinary measurements and manual experiment backgrounds.
        return digest(context)
    }

    static func prepare(_ entry: LibraryEntry, state: AutoTuneState, blockedKeys: Set<String>) -> DeckTuneStore.Preparation? {
        let path = entry.windowsPath
        guard eligible(entry), let file = store(path), !AutoTune.analysisPending(path) else { return nil }
        let process = ProcessInfo.processInfo
        // An alias can suppress a default even if the PE only uses the
        // canonical name. Keep both spellings in the performance identity.
        let global = MadeiraConfig.all(fexKeys: DeckFEXOptions.tuningKeys, includeFEXAliases: true)
        // The later snapshot and handoff recheck still read their own inputs.
        let savedText = GameProfile(windowsPath: path).text
        var configuration = AutoTune.fingerprint(entry, savedText: savedText)
        if !DeckFEXOptions.tuningKeys.isEmpty {
            // A research launcher can change inherited settings across
            // restarts without touching either file. Keep stock profiles intact.
            let startup = exportDigest(researchEnvironment)
            if startup != exportDigest([:]) { configuration = digest([configuration, startup]) }
        }
        let identity = fingerprint(entry, configuration: configuration, kept: state.kept, global: global)
        // Include the recommended file even when a compatibility rule may
        // raise a listed value. Performance experiments never do so.
        var keys = blockedKeys
        keys.formUnion(global.keys)
        keys.formUnion(MadeiraConfig.parse(savedText).keys)
        keys.formUnion(state.layerLines.map(AutoTuneRules.key))
        var profile = DeckTuneProfile(fingerprint: identity, resolution: entry.resolution,
                                      bits: entry.bits, processors: process.processorCount, api: entry.graphicsAPI,
                                      keys: keys, cpuOverride: entry.cpuCount != nil)
        profile.translatorIdentity = translatorIdentity
        let repair = waitingForRepair(state)
        var blocked: String?
        if process.isLowPowerModeEnabled { blocked = DeckTuneReason.lowPowerAtLaunch.archived }
        if process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
            blocked = DeckTuneReason.hotAtLaunch.archived
        }
        do {
            return try file.prepare(profile, ask: AutoTuneAsk.on, repair: repair, blocked: blocked,
                                    translator: translator(entry, state: state, keys: keys, profile: profile))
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
        // An editor can change a setting and undo it before this scan.
        // Require the actual Wine export, even when both files look unchanged.
        // Still roll back failures and player vetoes.
        if compatible, report.played, run.rejectedByPlayer != true,
           let expected = run.researchFiles, run.researchExportMatched != true || researchFiles(path) != expected {
            cancel(run, path: path)
            return nil
        }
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
