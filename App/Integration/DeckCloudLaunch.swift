// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import SwiftUI
import Combine

extension Publisher where Failure == Never {
    /// Only refresh this game's page. Remove duplicates before dropping the
    /// initial snapshot so another game's first update cannot trigger a reload.
    func deckCloudChanges<Key: Hashable, State: Equatable>(for game: Key) -> AnyPublisher<Void, Never>
        where Output == [Key: State] {
        map { $0[game] }.removeDuplicates().dropFirst()
            .throttle(for: .milliseconds(180), scheduler: RunLoop.main, latest: true)
            .receive(on: RunLoop.main) // @Published sends before its value changes.
            .map { _ in () }.eraseToAnyPublisher()
    }
}

/// The request belongs to the game being launched, independent of library focus.
@MainActor @Observable final class DeckCloudLaunch {
    struct Result {
        let gameID: String
        // The session art uses a local library ID for Epic titles.
        let sessionID: String?
        let name: String
        let status: DeckCloudStatus
    }
    private(set) var result: Result?
    private(set) var epicGame: (app: String, name: String)?
    private var pending: Task<Void, Never>?

    func clear() {
        pending?.cancel()
        pending = nil
        epicGame = nil
        result = nil
    }

    /// Display a fresh result during normal launch preparation, without delaying Play.
    private func report(_ gameID: String, _ name: String, _ status: DeckCloudStatus?, sessionID: String? = nil) {
        clear()
        guard let status, status.hasSaves else { return }
        result = Result(gameID: gameID, sessionID: sessionID, name: name, status: status)
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.clear() }
        }
    }

    /// Join the automatic Epic comparison started by sign-in or opening the page.
    /// If Play came first, use that same automatic check, which respects auto-upload.
    /// Cancelling Play leaves the transfer running and never chooses a save version.
    func prepare(_ game: BCDGame, retry: @escaping () -> Void) -> Bool {
        guard epicGame == nil else { return false }
        clear()
        guard game.store == .epic, BCDEpic.shared.signedIn,
              let app = BCDEpicRules.claimedApp(game.id, enabled: BCDEpic.enabled),
              let id = BCDEpic.shared.installs[app]?.entryID,
              let entry = LibraryModel.shared.entries.first(where: { $0.id == id }),
              BCDEpicCloud.isOn(entry) else { return true }
        let cloud = BCDEpicCloud.shared
        if !cloud.isSyncing(app), cloud.states[app] != nil {
            var details = BCDGameDetails()
            BCDGamePageLive.deckEpicCloud(app, entry, into: &details)
            report(game.id, game.title, details.deckCloudStatus, sessionID: BCDLiveID.local(id))
            return true
        }
        let generation = cloud.generation
        epicGame = (app, game.title)
        pending = Task { [weak self] in
            guard !Task.isCancelled else { return }
            if !cloud.isSyncing(app), cloud.states[app] == nil, cloud.generation == generation {
                await Task { await cloud.check(app) }.value
            }
            if cloud.isSyncing(app) {
                for await active in cloud.$busy.values where !active.contains(app) { break }
            }
            guard let self, !Task.isCancelled, self.epicGame?.app == app else { return }
            self.pending = nil
            self.epicGame = nil
            let library = LibraryModel.shared
            guard cloud.generation == generation, BCDEpic.shared.signedIn,
                  BCDEpic.shared.installs[app]?.entryID == id, library.current == nil, library.error == nil,
                  let current = library.entries.first(where: { $0.id == id }), BCDEpicCloud.isOn(current),
                  UIApplication.shared.applicationState == .active, let state = cloud.states[app] else { return }
            if case .failed = state.phase {
                library.error = deckText("《\(game.title)》的 Epic 云存档同步失败，游戏未启动。请在游戏详情页点「Epic 云存档」查看原因并重试。",
                    "Epic Cloud couldn't sync saves for \(game.title), so the game didn't start. Open Epic Cloud on the game page for details and try again.")
            } else if state.verdict == .conflict {
                library.error = deckText("《\(game.title)》的存档有冲突。请在游戏详情页点「Epic 云存档」，选择要保留的版本。",
                    "Saves conflict for \(game.title). Open Epic Cloud on the game page to choose which saves to keep.")
            } else {
                retry()
            }
        }
        return false
    }

    func ready(_ appID: Int, name: String) {
        let steam = SteamOwnedLibrary.shared
        guard SteamOwnedLibrary.cloudPlayCheck, steam.signedIn, steam.cloud[appID]?.phase == .ready else {
            clear()
            return
        }
        var details = BCDGameDetails()
        BCDGamePageLive.deckSteamCloud(appID, into: &details)
        report(BCDLiveID.steam(appID), name, details.deckCloudStatus)
    }

    static func steamProgress(_ appID: Int, waiting: Bool = false) -> DeckCloudStatus? {
        guard SteamOwnedLibrary.cloudPlayCheck, SteamOwnedLibrary.shared.signedIn else { return nil }
        switch SteamOwnedLibrary.shared.cloud[appID]?.phase {
        case .downloading(let done, let total):
            return DeckCloudStatus(.moving(up: false, done: done, total: total))
        case .uploading(let done, let total):
            return DeckCloudStatus(.moving(up: true, done: done, total: total))
        case .checking, nil: return DeckCloudStatus(.checking)
        default:
            // A stale comparison can still be present while settleCloud starts.
            if waiting { return DeckCloudStatus(.checking) }
            var details = BCDGameDetails()
            BCDGamePageLive.deckSteamCloud(appID, into: &details)
            return details.deckCloudStatus
        }
    }
}

extension BCDGame {
    @MainActor var deckLaunchSaves: DeckCloudStatus? {
        guard let result = BCDLiveStore.shared.deckCloud.result,
              result.gameID == id || result.sessionID == id else { return nil }
        return result.status
    }
}

/// Keep the controller dialog's identity and selection stable as the numbers change.
struct DeckSteamCloudPrompt: View {
    let appID: Int
    @ObservedObject private var steam = SteamOwnedLibrary.shared

    var body: some View {
        if let status = DeckCloudLaunch.steamProgress(appID, waiting: steam.cloudWaitingFor == appID) {
            Text(verbatim: status.detail).font(.subheadline.bold().monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
            if let fraction = status.fraction {
                ProgressView(value: fraction).tint(DeckInk.active).accessibilityHidden(true)
            }
        }
    }
}

struct DeckEpicLaunchNote: View {
    let app: String
    let name: String
    let cancel: () -> Void
    @ObservedObject private var cloud = BCDEpicCloud.shared

    var body: some View {
        let state = cloud.state(app)
        if let status = DeckCloudStatus(state.deckTransfer ?? .checking, names: .epic) {
            DeckCloudLaunchNote(game: name, status: status, cancel: cancel)
        }
    }
}

extension BCDEpicCloudState {
    var deckTransfer: BCDCloudSaves? {
        switch phase {
        case .downloading, .uploading: .moving(up: phase == .uploading, done: partsDone, total: partsTotal)
        default: nil
        }
    }
}

extension LibraryModel.CloudNotice {
    @MainActor var deckMessage: String {
        guard kind == .syncing, let status = DeckCloudLaunch.steamProgress(appID) else { return message }
        return status.detail + "\n\n" + message
    }
}
#endif
