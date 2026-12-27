// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

enum DeckTuneLive {
    static let changed = Notification.Name("GLaDiOS.performance.changed")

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

    static func prepare(_ entry: LibraryEntry, state: AutoTuneState, blockedKeys: Set<String>) -> DeckTuneRun? {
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
            return try file.prepare(profile, ask: AutoTuneAsk.on, repair: repair, blocked: blocked)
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
                LogStore.shared.log("[autotune] performance \(event.result.rawValue) trial=\(run.trial?.rawValue ?? "-") verified=\(verified)")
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
