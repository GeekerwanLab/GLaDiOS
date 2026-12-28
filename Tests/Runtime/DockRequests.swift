// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// check_partners.py supplies the actual gates, dockEnded and reconcileSession.
@MainActor final class DockStartScreen {
    static let shared = DockStartScreen()
    static var launchGate = DockLaunchGate()
    var active = false
}

@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static var sessionsThisRun = 0
    var current: Int?
}

// The host fixture never consults UIKit.
@MainActor struct UIApplication {
    enum State { case active, background }
    static var shared = UIApplication()
    var applicationState = State.active
}

enum SteamLog { static func event(_ message: String) {} }
struct SteamWorkshopModel {
    static let shared = Self()
    func stopForSession() {}
}

enum DeckMacPlayer { static let running = false }
func wine_process_is_running() -> Int { 0 }
func wineserver_is_running() -> Int { 0 }

@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    let gate = SteamConnectionGate(close: {}, reopen: {})
    var waits = [CheckedContinuation<Void, Never>]()

    static let enabled = true
    var inSession = false, achievementRevision = 0, cloudAccessRevision = 0
    struct Download {
        enum State { case active, queued, paused }
        var state: State
    }
    var active: (id: Int, task: Task<Void, Never>)?
    var downloads = [Int: Download]()
    var queue = [Int](), resumed = [Int](), resumeAfterBackgroundIDs = [Int]()
    var resumeAfterSession = Set<Int>()
    var backgroundExpired = false

    func refreshPlaytime() async {}
    func install(_ id: Int) { resumed.append(id) }

    func prepareDock() async {
        sessionChanged(active: true)
        reconcileSession() // a download timer fires before the hold
        sessionChanged(active: false) // a Mac or local start already ended
        precondition(inSession && !gate.open)
        await gate.holdForDock()
        await withCheckedContinuation { waits.append($0) }
    }
}

@main @MainActor enum DockRequests {
    static let steam = SteamOwnedLibrary.shared

    static func play(_ time: Double) -> DeckDockRequest {
        precondition(!DockStartScreen.launchGate.busy(now: time))
        DockStartScreen.launchGate.begin(now: time)
        return DeckDockRequest()
    }

    static func start(_ request: DeckDockRequest) async -> Task<Bool, Never> {
        let before = steam.waits.count
        let task = Task { await request.prepareSteam() }
        for _ in 0..<1000 {
            if steam.waits.count > before { return task }
            await Task.yield()
        }
        preconditionFailure("Dock did not enter its Steam wait")
    }

    static func complete(_ task: Task<Bool, Never>, at index: Int, expect: Bool) async {
        steam.waits.remove(at: index).resume()
        let accepted = await task.value
        precondition(accepted == expect)
    }

    static func main() async {
        let a = play(0)
        let first = await start(a)
        precondition(DockStartScreen.launchGate.busy(now: 59.999))
        let b = play(60)
        let second = await start(b)
        precondition(!a.resumeIfCurrent() && b.resumeIfCurrent())
        await complete(first, at: 0, expect: false)
        precondition(steam.gate.heldForDock && DockStartScreen.launchGate.busy(now: 60.125))

        let third = await start(play(120))
        await complete(third, at: 1, expect: true)
        DockStartScreen.shared.active = true
        DockStartScreen.launchGate.end()
        await complete(second, at: 0, expect: false)
        precondition(steam.gate.heldForDock && !steam.gate.open)
        DockStartScreen.shared.active = false
        steam.dockEnded()
        precondition(steam.gate.open)

        // The replacement exits before preparing, or fails validation while
        // the earlier request is still waiting for the socket to close.
        for (now, validationFailed) in [(180.0, false), (300.0, true)] {
            let old = await start(play(now))
            _ = play(now + 60)
            DockStartScreen.launchGate.end()
            if validationFailed { steam.dockEnded() }
            await complete(old, at: 0, expect: false)
            precondition(steam.gate.open && !steam.gate.heldForDock)
        }

        let dock = await start(play(420))
        LibraryModel.sessionsThisRun += 1
        LibraryModel.shared.current = 1
        await complete(dock, at: 0, expect: false)
        precondition(!steam.gate.heldForDock && !steam.gate.open && !DockStartScreen.launchGate.busy(now: 421))
        LibraryModel.shared.current = nil
        steam.reconcileSession()
        precondition(steam.gate.open && !DeckDockRequest.preparingSteam)

        // Stopping at the cloud prompt still supersedes an old lookup.
        let lookup = play(430)
        precondition(DeckDockRequest.canCheckSteam(now: 490, retry: { preconditionFailure() }))
        precondition(!lookup.resumeIfCurrent() && !DockStartScreen.launchGate.busy(now: 490))

        // Only the latest selection gets to check cloud saves and options.
        let waiting = await start(play(500))
        var checked = [Int]()
        precondition(!DeckDockRequest.canCheckSteam(now: 560) { checked.append(2) })
        precondition(DockStartScreen.launchGate.busy(now: 619.999))
        precondition(!DockStartScreen.launchGate.busy(now: 620))
        precondition(!DeckDockRequest.canCheckSteam(now: 620) {
            precondition(steam.gate.open && !steam.inSession)
            checked.append(3)
        })
        precondition(checked.isEmpty)
        await complete(waiting, at: 0, expect: false)
        precondition(checked == [3] && !DockStartScreen.launchGate.busy(now: 621))

        // An accepted Mac check can fail or finish before Dock returns.
        steam.downloads = [8: .init(state: .queued)]
        steam.queue = [8]
        let pending = await start(play(680))
        DeckDockRequest.supersede()
        precondition(!DockStartScreen.launchGate.busy(now: 681) && steam.resumed.isEmpty)
        await complete(pending, at: 0, expect: false)
        precondition(steam.gate.open && !steam.inSession && steam.resumed == [8])

        // The cancelled download can also outlast the first 30-second wait.
        for (time, pause) in [(740.0, false), (800.0, true)] {
            steam.resumed = []
            steam.active = (7, Task {})
            steam.downloads = [7: .init(state: .active), 8: .init(state: .queued)]
            steam.queue = [8]
            let old = await start(play(time))
            DeckDockRequest.supersede()
            precondition(!DockStartScreen.launchGate.busy(now: time + 1))
            await complete(old, at: 0, expect: false)
            precondition(steam.gate.open && !steam.inSession && steam.resumed.isEmpty)
            if pause { steam.pause(7) }
            steam.downloads[7]?.state = .paused
            steam.downloadEnded()
            precondition(steam.resumed == (pause ? [8] : [7, 8]))
            precondition(steam.resumeAfterSession.isEmpty)
        }

        // Only the cancelled active item remains. The background queue
        // is empty, but a late session resume must wait for activation.
        steam.resumed = []
        steam.active = (7, Task {})
        steam.downloads = [7: .init(state: .active)]
        steam.queue = []
        let late = await start(play(900))
        DeckDockRequest.supersede()
        await complete(late, at: 0, expect: false)
        UIApplication.shared.applicationState = .background
        steam.pauseForBackground()
        steam.downloads[7]?.state = .paused
        steam.downloadEnded()
        precondition(steam.resumed.isEmpty && steam.resumeAfterSession == [7])
        precondition(steam.resumeAfterBackgroundIDs.isEmpty)
        UIApplication.shared.applicationState = .active
        steam.resumeAfterBackground()
        steam.resumeAfterBackground()
        precondition(steam.resumed == [7] && steam.resumeAfterSession.isEmpty)
    }
}
