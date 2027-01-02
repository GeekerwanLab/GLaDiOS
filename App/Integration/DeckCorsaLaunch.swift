// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import SwiftUI
import UIKit

/// A decision belongs to one Play request. Dismissing the sheet without an
/// action never edits the profile or starts Steam, JIT or a Windows process.
@MainActor final class DeckCorsaLaunch: ObservableObject {
    static let shared = DeckCorsaLaunch()
    static let defaultsKey = "GLaDiOS.assetto.quickDrive.v1"
    enum Decision {
        case original
        case drive(DeckCorsa.Choice, DeckCorsa.Files)
    }
    struct Request: Identifiable {
        let id = UUID()
        let files: DeckCorsa.Files
        let play: (Decision) -> Void
    }
    @Published var request: Request?
    private var pending: (() -> Void)?
    var busy: Bool { request != nil || pending != nil }

    private static func files(_ game: DockGame) throws -> DeckCorsa.Files {
        guard game.id == DeckCorsa.app, game.installed, !game.deckMac,
              SteamOwnedLibrary.shared.downloads[game.id] == nil else { throw DeckFileError.busy }
        let path = try DeckInstallLocation(entry: game.library + "/common/" + game.installDir, steam: true)
        let drive = MadeiraDock.drive
        let root = try path.open(drive: drive, other: []) { mount in
            ExternalDrives.shared.mountAll()
            return try ExternalDrives.nativeURL(mount, write: false)
        }
        return DeckCorsa.Files(game: root, drive: drive)
    }

    private static func environment(_ game: DockGame, _ entry: LibraryEntry?) -> [String: String] {
        let gameConfig = GameProfile(windowsPath: entry?.windowsPath ?? game.windowsInstallPath).values
        var values = MadeiraConfig.all().merging(MadeiraConfig.parse(entry?.gameConfigText ?? "")) { $1 }
        values.merge(gameConfig) { $1 }
        for key in [DeckCorsa.swapKey, DeckCorsa.endKey, DeckCorsa.librariesKey] where values[key] == nil {
            values[key] = getenv(String(key.dropFirst(4))).map { String(cString: $0) }
        }
        return values
    }

    func offer(_ game: DockGame, entry: LibraryEntry?, options: [SteamLaunchOption]?,
               play: @escaping (Decision) -> Void) throws -> Bool {
        guard game.id == DeckCorsa.app else { return false }
        let key = entry?.steamLaunchOption.flatMap(UInt32.init(exactly:)) ?? 0
        let option = options?.first(where: { $0.index == key })
        guard DeckCorsa.eligible(appID: game.id, arguments: entry?.arguments ?? "", executable: option?.executable,
                                 custom: entry?.startsSteamGameDirectly == true || game.customExecutables),
              entry?.steamLaunchOption == nil || option != nil,
              Self.environment(game, entry)[DeckCorsa.swapKey] == nil else { return false }
        request = Request(files: try Self.files(game), play: play)
        return true
    }

    func choose(_ item: Request, _ decision: Decision) {
        guard request?.id == item.id else { return }
        pending = { item.play(decision) }
        request = nil
    }

    func dismissed() {
        let action = pending
        pending = nil
        if UIApplication.shared.applicationState == .active { action?() }
    }

    /// Apply only to this launch. Never save the redirect in the library or game folder.
    static func profile(_ entry: LibraryEntry, game: DockGame, option: SteamLaunchOption?) throws -> LibraryEntry {
        guard entry.steamAppID == game.id,
              DeckCorsa.eligible(appID: game.id, arguments: entry.arguments, executable: option?.executable,
                                 custom: entry.startsSteamGameDirectly || game.customExecutables) else { throw DeckFileError.changed }
        let values = environment(game, entry)
        guard values[DeckCorsa.swapKey] == nil else { throw DeckFileError.changed }
        var lines = [DeckCorsa.swapKey + " = " + DeckCorsa.swap]
        if values[DeckCorsa.endKey] == nil { lines.append(DeckCorsa.endKey + " = 1") }
        if let list = DeckPartnerPlan.mergingLibraries(["d3dx11_43"], existing: values[DeckCorsa.librariesKey]) {
            lines.append(DeckCorsa.librariesKey + " = " + list)
        }
        var session = entry
        session.config = ([entry.config ?? ""] + lines).joined(separator: "\n")
        return session
    }

    static func prepare(_ decision: Decision?, game: DockGame, display: DeckDisplayPolicy.Mode,
                        request: DeckDockRequest) async throws -> Bool {
        guard case let .drive(choice, original) = decision else { return true }
        let source = try files(game)
        guard original.game.matches(source.game) else { throw DeckFileError.changed }
        let plan = try await Task.detached(priority: .userInitiated) {
            try source.prepare(choice, display: display)
        }.value
        defer { plan?.discard() }
        guard request.resumeIfCurrent() else { return false }
        guard StikJITHelper.ready, !Task.isCancelled, UIApplication.shared.applicationState == .active,
              LibraryModel.shared.current == nil, wine_process_is_running() == 0, wineserver_is_running() == 0,
              try source.game.matches(files(game).game) else { throw DeckFileError.busy }
        try plan?.commit(overwrite: true)
        UserDefaults.standard.set(try JSONEncoder().encode(choice), forKey: defaultsKey)
        LogStore.shared.log("[assetto] practice prepared graphics=\(choice.graphics.rawValue)")
        return true
    }

}

struct DeckCorsaPrompt: ViewModifier {
    @ObservedObject private var flow = DeckCorsaLaunch.shared
    func body(content: Content) -> some View {
        content.sheet(item: $flow.request, onDismiss: flow.dismissed) { item in
            DeckCorsaSheet(item: item)
        }
    }
}
#endif
