// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// mac_games.sh supplies DeckMacPlayer's real check, failure and cleanup paths.
// No live library, JIT request or UIKit window is involved.
@MainActor enum MacLaunchFailure {
    struct Window {
        struct Host { let presentedViewController: Int? }
        var isKeyWindow = true
        var rootViewController: Host?
    }
    struct Scene {
        let keyWindow: Window? = Window(rootViewController: .init(presentedViewController: 1))
        enum State { case foregroundActive }
        let activationState = State.foregroundActive
    }
    private struct UIApplication {
        static let shared = Self()
        let bcdAppScenes = [Scene()]
    }
    private final class LibraryModel {
        static let shared = LibraryModel()
        static let restartMessage = "restart"
        var startingJIT: Int?
        var restartNotice: String?
        var error: String?
    }
    private final class DeckJITNetwork {
        static let shared = DeckJITNetwork()
        var busy = false
    }
    private enum DeckVPNError: LocalizedError {
        case busy
        var errorDescription: String? { "connection already in use" }
    }
    private enum DeckMacEngine {
        static let available = true
        enum Failure: Error {}
    }
    private struct LogStore {
        static let shared = Self()
        func log(_ text: String) {}
    }
    struct BCDGame {
        let id = 42
        let deckMacReady = true
    }
    private enum BCDLiveID {
        case steam(Int)
        static func parse(_ id: Int) -> Self? { .steam(id) }
    }
    private struct SteamGamesModel {
        static let shared = Self()
        let games = [BCDGame()]
    }
    private struct SteamOwnedLibrary {
        static let shared = Self()
        func game(_ id: Int) -> Int { id }
    }
    private enum DeckMacPorts {
        static func port(_ id: UInt32) -> Int? { nil }
        static func installed(_ game: BCDGame, owned: Int) -> Bool { game.id == owned }
    }
    private enum BCDLiveSessionArt {
        static func game(for: Install.Entry, dockAppID: Int) -> BCDGame { BCDGame() }
    }
    final class DeckMacLaunch {
        enum BCDStartingAction { case close, toggleLog, other }
        struct Feed {
            struct Info { var logShown = false }
            var info = Info()
        }
        var cover = Window()
        var feed = Feed()
        var cancel: (() -> Void)?
        var ended: Bool { finished }
        var presented = false
        var dismissFailure: (() -> Void)? { dismiss }
        var canRequestQuit: Bool { false }
        func confirmWaitingQuit() { preconditionFailure() }
        func refresh() {}

        enum Stage { case preparing }
        let scene = Scene()
        var canceled = false, finished = false, active = true
        var failure: String?
        var dismiss: (() -> Void)?
        init(game: BCDGame, scene: Scene, connecting: Bool, passive: Bool = false) {
            cover.isKeyWindow = !passive
        }
        func adopt(_ game: BCDGame, in scene: Scene, connecting: Bool) -> Bool {
            cover.isKeyWindow = true
            return true
        }
        func advance(_ stage: Stage, _ text: String) {}
        func awaitForeground() async -> Bool { active }
        func finish() {
            finished = true
            active = false
            dismiss = nil
        }
        func showFailure(_ text: String, dismiss: @escaping () -> Void) -> Bool {
            guard active else { return false }
            failure = text
            self.dismiss = dismiss
            return true
        }
    }
    enum Scenario: CaseIterable {
        case interrupted, transport, onDemand, rawURL, inactive, canceled, canceledLate, replaced, denied
        case busyBefore, busyDuring, success
    }
    struct Install {
        struct Entry { let id = 1 }
        struct Match {
            let appID = 42
            let profile: Int? = nil
        }
        let entry = Entry(), match = Match()
        let scenario: Scenario
        var onDemand: Bool { scenario == .onDemand || scenario == .rawURL }
        func current() throws -> Bool { true }
    }
    struct Prepared {}
    private static let free = true
    private static var attempts = 0

    private static func prepare(_ install: Install, state: DeckMacLaunch) async throws -> Prepared {
        if install.scenario == .onDemand { throw CancellationError() }
        if install.scenario == .rawURL { throw URLError(.cancelled) }
        return try await DeckMacTrial.lookup {
            preconditionFailure("unexpected retry")
        } request: {
            attempts += 1
            switch install.scenario {
            case .transport: throw URLError(.cancelled)
            case .canceled: state.canceled = true
            case .canceledLate:
                state.canceled = true
                throw DeckMacTrial.Failure.source
            case .inactive: state.active = false
            case .replaced: LibraryModel.shared.startingJIT = 2
            case .denied: throw DeckMacTrial.Failure.license
            case .busyDuring:
                DeckJITNetwork.shared.busy = true
                return Prepared()
            case .success: return Prepared()
            default: break
            }
            throw CancellationError()
        }
    }

    private static func testCommands() {
        let game = BCDGame()
        var lastDismiss: (() -> Void)?
        for key in ["accept", "back"] {
            precondition(!routeCommand(key))
            let page = coverForDismissal(game)!
            precondition(!busy && !page.cover.isKeyWindow && routeCommand(key))
            handOver(page) {
                precondition(handoff === page && routeCommand("x") && !page.feed.info.logShown)
                precondition(page.adopt(game, in: page.scene, connecting: false))
                failed("sample", on: page)
            }
            lastDismiss?() // A late callback must leave the new attempt alone.
            precondition(pending === page && routeCommand("x") && page.feed.info.logShown)
            page.cover.isKeyWindow = false
            precondition(routeCommand(key) && !page.finished)
            page.cover.isKeyWindow = true
            lastDismiss = page.dismiss
            precondition(routeCommand(key) && page.finished && !busy)
            lastDismiss?()
            precondition(!routeCommand(key))
        }
        // Back may request cancellation only once. The still-running
        // preflight owns all commands until it acknowledges cancellation.
        let cancelPage = coverForDismissal(game)!
        var requests = 0
        handOver(cancelPage) {
            precondition(cancelPage.adopt(game, in: cancelPage.scene, connecting: false))
            pending = cancelPage
            cancelPage.cancel = { requests += 1 }
        }
        precondition(routeCommand("accept") && requests == 0)
        precondition(routeCommand("back") && cancelPage.canceled && requests == 1 && busy)
        precondition(routeCommand("back") && requests == 1)
        jitCanceled()
        precondition(cancelPage.finished && !routeCommand("back"))

        var abandoned = coverForDismissal(game)
        precondition(routeCommand("back"))
        abandoned?.active = false
        precondition(!routeCommand("back"))
        abandoned?.active = true
        abandoned = nil
        precondition(!routeCommand("back"))
        let stale = coverForDismissal(game)!
        let rejected = coverForDismissal(game)!
        handOver(stale) {}
        precondition(stale.finished && routeCommand("back"))
        handOver(rejected) {}
        precondition(rejected.finished && !routeCommand("back"))
        running = true
        precondition(routeCommand("accept") && routeCommand("back"))
        running = false
        precondition(!routeCommand("accept"))
        print("Steam Mac: passive cover, failure dismissal and running controller ownership passed")
    }

    static func test() async {
        testCommands()
        let library = LibraryModel.shared
        for scenario in Scenario.allCases {
            let cover = DeckMacLaunch(game: BCDGame(), scene: Scene(), connecting: true)
            library.startingJIT = nil
            library.error = nil
            attempts = 0
            DeckJITNetwork.shared.busy = scenario == .busyBefore
            handoff = cover
            var ready = false
            let install = Install(scenario: scenario)
            check(install) { _ in ready = true }
            handoff = nil
            if scenario == .busyBefore {
                precondition(!busy && attempts == 0 && !ready && library.startingJIT == nil)
                precondition(library.error == DeckVPNError.busy.localizedDescription)
                continue
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while !ready && !cover.finished && cover.failure == nil {
                precondition(ContinuousClock.now < deadline, "launch did not finish: \(scenario)")
                await Task.yield()
            }
            precondition(ready == (scenario == .success) && attempts == (install.onDemand ? 0 : 1))
            let expected: Int? = ready ? 1 : scenario == .replaced ? 2 : nil
            precondition(library.startingJIT == expected && library.restartNotice == nil)
            let interrupted = deckText("启动准备已中断", "Launch preparation was interrupted")
            switch scenario {
            case .success: precondition(busy && !cover.finished && cover.failure == nil)
            case .canceled, .canceledLate, .replaced: precondition(!busy && cover.finished && cover.failure == nil)
            case .inactive:
                precondition(!busy && cover.finished && library.error?.hasPrefix(interrupted) == true)
            default:
                precondition(busy && !cover.finished && cover.failure != nil, "lost launch failure: \(scenario)")
                if scenario == .denied {
                    precondition(cover.failure == DeckMacTrial.Failure.license.localizedDescription)
                } else if scenario == .busyDuring {
                    precondition(DeckJITNetwork.shared.busy && cover.failure == DeckVPNError.busy.localizedDescription)
                } else {
                    precondition(cover.failure?.hasPrefix(interrupted) == true)
                }
                cover.dismiss?()
                precondition(!busy)
            }
            if scenario != .inactive { precondition(library.error == nil) }
            jitCanceled()
        }
        print("Steam Mac: interrupted preparation, explicit cancel, stale launch and error fallback passed")
    }
}
