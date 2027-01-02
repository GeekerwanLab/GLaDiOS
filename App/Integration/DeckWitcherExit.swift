// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !BCD_PREVIEW
import Foundation

/// The 5.02 DX12 child can start just before REDprelauncher returns -1.
/// In this order the generic wrapper rule attributes that earlier status to
/// the game even after it rendered and exited normally. Keep all of the
/// generic checks, including its lazy read of the final Steam host report.
enum DeckWitcherExit {
    static func verdict(_ table: DockProcessTable, steamID: Int?, places: SteamLaunchScene.Places,
                        grace: Double, anyStatus: Bool, rendered: Bool, closeRenderedCleanExit: Bool,
                        host: () -> DockHostState) -> DockGameEndRules.Verdict {
        var cleanHost = false
        let original = DockGameEndRules.verdict(table, places: places, grace: grace,
                                                anyStatus: anyStatus, rendered: rendered,
                                                closeRenderedCleanExit: closeRenderedCleanExit) {
            let state = host()
            cleanHost = state.finished && state.finishedCleanly && state.gameRan && state.gameOver
            return state
        }
        guard steamID == DeckPoolLayout.witcher3ID, !anyStatus, rendered, closeRenderedCleanExit,
              cleanHost, case .end(UInt32.max, "redprelauncher.exe", _) = original,
              table.complete, table.untracked == 0 else { return original }

        var launcher: DockProcess?
        var game: DockProcess?
        for process in table.processes where !process.helper {
            switch SteamLaunchScene.owner(process.path, places: places) {
            case .client, .helper: continue
            case .unknown: return original
            case .other: break
            }
            guard !process.running, !process.crashReported, process.endedAgo >= grace,
                  process.endedAgo.isFinite, process.lived.isFinite else { return original }
            switch process.fileName {
            case "redprelauncher.exe" where launcher == nil: launcher = process
            case "witcher3.exe" where game == nil: game = process
            default: return original
            }
        }
        guard let launcher, let game, launcher.status == UInt32.max, (0...5).contains(launcher.lived),
              game.status == 0, game.lived >= DockGameEndRules.shortExitSeconds,
              abs(game.endedAgo + game.lived - launcher.endedAgo) <= 3 else { return original }
        let image = SteamLaunchScene.path(launcher.path)
        let root = image.dropLast(launcher.fileName.count)
        guard root.hasSuffix("\\"), root.count > 3,
              SteamLaunchScene.path(game.path) == root + "bin\\x64_dx12\\witcher3.exe" else { return original }
        return .renderedCleanExit(file: game.fileName, lived: game.lived)
    }
}
#endif
