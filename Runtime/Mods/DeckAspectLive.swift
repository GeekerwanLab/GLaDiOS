// SPDX-License-Identifier: GPL-3.0-only
// Appended to the engine-bound BCDAspectRatioModsLive.swift.
extension BCDAspectRatioModsLive {
    func hasAspectFix(for game: BCDGame) -> Bool {
        guard game.store == .steam, game.state.isInstalled, game.place == .device,
              case .steam(let id)? = BCDLiveID.parse(game.id),
              Self.catalog()?.mod(forSteamAppID: id) != nil else { return false }
        return SteamGamesModel.shared.games.contains {
            $0.id == id && $0.installed && $0.library == SteamInstallPaths.libraryRelative
        }
    }

    static func followMonitor(_ entry: LibraryEntry) {
        guard let appID = entry.steamAppID, entry.desktop != true,
              FileManager.default.fileExists(atPath: support.path),
              let ctx = verifiedSteamInstall(appID),
              let resolution = BCDAspectRatioINI.parseResolution(entry.resolution) else { return }
        let installer = BCDAspectRatioInstaller(root: ctx.root, vault: vault(for: ctx.root))
        guard installer.hasAnyInstalledMod(), let mod = catalog()?.mod(forSteamAppID: appID),
              mod.supportsResolutionSync, LibraryModel.shared.current == nil,
              GameMover.shared.moving == nil, wine_process_is_running() == 0,
              wineserver_is_running() == 0, !SteamOwnedLibrary.shared.hasLocalModConflict else { return }
        do {
            if try installer.followMonitor(mod, width: resolution.width, height: resolution.height) {
                LogStore.shared.log("[aspect-ratio] synced \(mod.id) to \(resolution.width)x\(resolution.height)")
            }
        } catch {
            // A supplemental mod is optional. A missing or edited file should
            // not prevent the player from starting their original game.
            LogStore.shared.log("[aspect-ratio] skipped automatic sync for \(mod.id)")
        }
    }

    // A developer can put the *unmodified* archive in GLaDiOS's Files folder.
    // Merely copying a file here never installs it. The user chooses local
    // installation, and both routes validate the archive against the catalog.
    private func archiveName(_ mod: BCDAspectRatioModEntry) -> String? {
        guard mod.source.kind == "archive", !mod.isManual, !mod.isAuthorDownload,
              let source = mod.source.path, let digest = mod.source.sha256, digest.count == 64,
              let remote = BCDAspectRatioCatalog.pinnedRawURL(for: source),
              remote.pathExtension.lowercased() == "zip" else { return nil }
        return remote.lastPathComponent
    }
}
