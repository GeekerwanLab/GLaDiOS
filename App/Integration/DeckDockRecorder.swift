// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.

#if !BCD_PREVIEW
/// Correct a missing helper flag for the CRS video recorder only after a
/// sibling game has rendered, run past the failure and exited successfully.
/// The normal Dock rules still decide whether the session can end.
enum DeckDockRecorder {
    static func recovered(_ table: DockProcessTable, places: SteamLaunchScene.Places,
                          drewFrames: Bool) -> DockProcessTable? {
        guard drewFrames, table.complete, table.untracked == 0,
              let index = table.processes.firstIndex(where: { !$0.helper && $0.fileName == "crs-video.exe" })
        else { return nil }
        let capture = table.processes[index]
        let limit = DockGameEndRules.shortExitSeconds
        guard !capture.running, !capture.crashReported, capture.lived < limit,
              capture.status == 0xc0000409 || capture.status == 0xc0000135 else { return nil }
        let shared = DockGameEndRules.valveShared(places)
        let programs = table.processes.filter { process in
            guard !process.helper, SteamLaunchScene.owner(process.path, places: places) == .other else { return false }
            if let shared, SteamLaunchScene.path(process.path).hasPrefix(shared) { return false }
            return true
        }
        guard programs.contains(capture), programs.allSatisfy({ !$0.running && !$0.crashReported }),
              programs.filter({ DockGameEndRules.isCrash($0.status) }).count == 1,
              let game = programs.min(by: { $0.endedAgo < $1.endedAgo }),
              game.status == 0, game.fileName != capture.fileName,
              capture.endedAgo - game.endedAgo >= limit,
              capture.endedAgo + capture.lived <= game.endedAgo + game.lived + 0.001
        else { return nil }
        let folder = SteamLaunchScene.path(game.path).dropLast(game.fileName.count)
        guard folder.last == "\\", folder == SteamLaunchScene.path(capture.path).dropLast(capture.fileName.count)
        else { return nil }
        var corrected = table
        corrected.processes[index].helper = true
        return corrected
    }
}
#endif
