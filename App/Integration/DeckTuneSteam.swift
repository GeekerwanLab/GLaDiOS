// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation

extension DeckPoolLayout {
    /// Check the actual host, both for preflight and when the launch overlay is written.
    static func supportsDS2(_ id: Int?, dockGame: Int?) -> Bool {
        #if os(iOS)
        guard id == deathStranding2ID, dockGame == id else { return false }
        let status = EntitlementStatus.check()
        return supportsDS2(machine: BCDFoldableDevice.machine, memory: ProcessInfo.processInfo.physicalMemory,
                           increasedMemory: status.increasedMemory, extendedVA: status.extendedVA)
        #else
        return false
        #endif
    }
}

extension DeckTuneLive {
    /// The Dock install plan and selected partner launcher are known only
    /// after preflight. Recheck their extra lines before committing a run.
    static func checkSteamLaunch(_ id: UUID?, dockGame: Int? = nil, installing: Bool = false,
                                 ea: Bool = false, tuned: Set<String> = []) {
        guard let (entry, profile) = preparedOverlay(id) else { return }
        let pool = DeckPoolLayout.usesLaunchDefaults(entry.steamAppID, dockGame: dockGame)
        let partner = ea || dockGame == 447040 || dockGame == DeckPartnerPlan.redDead
        guard installing || pool || partner else { return }
        if !installing, let url = AutoTune.launchURL {
            let launch = DeckPoolLayout.settings(entry.gameConfigText, steamID: entry.steamAppID, active: url,
                                                  global: MadeiraConfig.url, dockGame: dockGame, previewAllDefaults: true,
                                                  ds2Mini: DeckPoolLayout.supportsDS2(entry.steamAppID, dockGame: dockGame))
            var text = launchConfig(profile, at: url, launch: launch)
            if partner, let dockGame {
                let launcher = ea ? BCDLauncherSpec.eaApp.launcherOnlyConfig : []
                text = DeckPartnerPlan.launchSettings(app: dockGame, ea: ea, active: text, launcher: launcher,
                                                      tuned: tuned, installing: false,
                                                      originalAllowsReserve: {
                    DeckPartnerPlan.allowEAReturnReserve(entry: entry.gameConfigText,
                        profileURL: GameProfile(windowsPath: entry.windowsPath).url)
                }) ?? text
            }
            if text.utf8.count <= nativeLimit { return }
        }
        LogStore.shared.log("[autotune] installer or insufficient launch config space; skipping performance settings")
        AutoTune.exportLayer(for: entry, measure: false)
    }
}
#endif
