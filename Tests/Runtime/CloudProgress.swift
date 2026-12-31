// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Minimal stand-ins for the live store. Use the actual cloud enum, view and launch logic.
import SwiftUI
import Combine

enum DeckInk {
    static let danger = Color.red, warning = Color.orange, success = Color.green, active = Color.blue
    static let shell = Color.white, muted = Color.gray, inset = Color.black, line = Color.clear
}
enum BCDStoreFront { case steam, epic, local }
struct BCDGame { let id: String, title: String, store: BCDStoreFront }
struct BCDGameDetails {
    var cloud: BCDCloudSaves?, cloudProblem: String?
    var cloudNames = BCDCloudNames()
}
extension BCDCloudNames {
    static let epic = Self(store: "Epic Games", cloud: "Epic Cloud", front: .epic, optIn: true)
}
enum BCDLiveID {
    static func steam(_ id: Int) -> String { "steam.\(id)" }
    static func local(_ id: UUID) -> String { "local." + id.uuidString }
}
@MainActor final class BCDLiveStore {
    static let shared = BCDLiveStore()
    let deckCloud = DeckCloudLaunch()
}
@MainActor final class SteamOwnedLibrary: ObservableObject {
    enum Phase: Equatable { case checking, downloading(Int, Int), uploading(Int, Int), ready }
    struct Save: Equatable { var phase: Phase }
    static let shared = SteamOwnedLibrary()
    static var cloudPlayCheck = true
    var signedIn = true
    var cloudWaitingFor: Int?
    @Published var cloud: [Int: Save] = [:]
}
struct LibraryEntry { let id: UUID; var enabled = true }
@MainActor final class LibraryModel {
    struct CloudNotice {
        enum Kind { case syncing, conflict }
        let appID: Int, kind: Kind, message: String
    }
    static let shared = LibraryModel()
    var current: UUID?, error: String?
    var entries = [LibraryEntry(id: UUID())]
}
@MainActor final class BCDEpic {
    static let shared = BCDEpic(), enabled = true
    var signedIn = true
    var installs = ["one": (entryID: LibraryModel.shared.entries[0].id, title: "Game")]
}
enum BCDEpicRules { static func claimedApp(_ id: String, enabled: Bool) -> String? { "one" } }
@MainActor final class UIApplication {
    static let shared = UIApplication()
    enum State { case active, background }
    var applicationState = State.active
}
struct BCDEpicCloudState {
    enum Phase: Equatable { case checking, downloading, uploading, ready, failed(String) }
    enum Verdict { case conflict }
    var phase: Phase, verdict: Verdict? = nil
    var partsDone = 1, partsTotal = 2
}
@MainActor final class BCDEpicCloud: ObservableObject {
    static let shared = BCDEpicCloud()
    var generation = 1, checks = 0
    @Published var busy: Set<String> = []
    var states = [String: BCDEpicCloudState]()
    static func isOn(_ entry: LibraryEntry) -> Bool { entry.enabled }
    func isSyncing(_ app: String) -> Bool { busy.contains(app) }
    func state(_ app: String) -> BCDEpicCloudState { states[app] ?? .init(phase: .checking) }
    func check(_ app: String) async { checks += 1; states[app] = .init(phase: .ready) }
}
@MainActor enum BCDGamePageLive {
    static func deckSteamCloud(_ id: Int, into details: inout BCDGameDetails) { details.cloud = .synced(matching: 1) }
    static func deckEpicCloud(_ app: String, _ entry: LibraryEntry, into details: inout BCDGameDetails) {
        details.cloudNames = .epic
        details.cloud = .synced(matching: 2)
    }
}

@main @MainActor enum CloudProgress {
    static func main() async throws {
        let zh = CommandLine.arguments.last == "zh-Hans"
        precondition(DeckLanguage.isChinese == zh)
        for unavailable: BCDCloudSaves? in [nil, .off, .unsupported, .signedOut] {
            precondition(DeckCloudStatus(unavailable) == nil)
        }
        let down = DeckCloudStatus(.moving(up: false, done: 7, total: 12))!
        precondition(down.fraction == 7.0/12 && down.working)
        precondition(down.title == (zh ? "Steam 云存档" : "Steam Cloud"))
        precondition(down.detail == (zh ? "正在下载 · 7/12 · 58%" : "Downloading · 7/12 · 58%"))
        let up = DeckCloudStatus(.moving(up: true, done: 2, total: 3), names: .epic)!
        precondition(up.detail == (zh ? "正在上传 · 66%" : "Uploading · 66%"))
        precondition(DeckCloudStatus(.moving(up: false, done: 0, total: 0))?.fraction == nil)
        precondition(DeckCloudStatus(.moving(up: true, done: 5, total: 4))?.fraction == 1)
        precondition(DeckCloudStatus(.moving(up: false, done: -1, total: 10))?.fraction == 0)
        precondition(DeckCloudStatus(.synced(matching: 0))?.hasSaves == false)
        precondition(DeckCloudStatus(.waiting(2))?.hasSaves == true)
        precondition(DeckCloudStatus(.synced(matching: 3), problem: "offline")?.state == .failed("offline"))
        precondition(DeckCloudStatus(.differ(1), problem: "offline")?.state == .differ(1))

        let launch = BCDLiveStore.shared.deckCloud, steam = SteamOwnedLibrary.shared
        steam.cloud[1] = .init(phase: .downloading(7, 12))
        let events = CurrentValueSubject<[Int: Int], Never>([1: 10])
        var received = [Int]()
        let watch = events.deckCloudChanges(for: 1).sink { received.append(events.value[1] ?? -1) }
        events.value[2] = 50
        try await Task.sleep(for: .milliseconds(230))
        precondition(received.isEmpty)
        events.value[1] = 15
        for _ in 0..<100 where received.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(received == [15])
        for progress in 16...40 { events.value[1] = progress }
        for _ in 0..<100 where received.last != 40 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(received.last == 40 && received.count < 26)
        watch.cancel()
        let notice = LibraryModel.CloudNotice(appID: 1, kind: .syncing, message: "Ask")
        precondition(notice.deckMessage == down.detail + "\n\nAsk")
        steam.cloud[1]?.phase = .uploading(5, 8)
        precondition(DeckCloudLaunch.steamProgress(1)?.fraction == 0.625)
        precondition(DeckCloudLaunch.steamProgress(2)?.state == .checking)
        steam.signedIn = false
        precondition(DeckCloudLaunch.steamProgress(1) == nil)
        steam.signedIn = true
        steam.cloud[1]?.phase = .ready
        precondition(DeckCloudLaunch.steamProgress(1, waiting: true)?.state == .checking)
        precondition(DeckCloudLaunch.steamProgress(1)?.state == .synced(matching: 1))
        launch.ready(1, name: "Game")
        precondition(BCDGame(id: "steam.1", title: "Game", store: .steam).deckLaunchSaves?.hasSaves == true)
        precondition(BCDGame(id: "steam.2", title: "Game", store: .steam).deckLaunchSaves == nil)
        SteamOwnedLibrary.cloudPlayCheck = false
        launch.ready(1, name: "Game")
        precondition(launch.result == nil && DeckCloudLaunch.steamProgress(1) == nil)

        let library = LibraryModel.shared, cloud = BCDEpicCloud.shared
        let game = BCDGame(id: "epic.one", title: "Game", store: .epic)
        var launches = 0
        func play() -> Bool { launch.prepare(game) { launches += 1 } }
        func settled() async throws {
            for _ in 0..<100 where launch.epicGame != nil { try await Task.sleep(for: .milliseconds(10)) }
            precondition(launch.epicGame == nil)
        }
        library.entries[0].enabled = false
        precondition(play() && cloud.checks == 0)
        library.entries[0].enabled = true
        precondition(!play() && !play())
        try await settled()
        precondition(launches == 1 && cloud.checks == 1 && play() && game.deckLaunchSaves?.names.front == .epic)
        let session = BCDGame(id: BCDLiveID.local(library.entries[0].id), title: "Game", store: .local)
        precondition(session.deckLaunchSaves?.names.front == .epic)
        precondition(BCDGame(id: BCDLiveID.local(UUID()), title: "Game", store: .local).deckLaunchSaves == nil)
        for event in ["success", "cancel", "switch", "disabled", "background", "session", "conflict", "failed"] {
            cloud.states["one"] = .init(phase: .downloading)
            cloud.busy = ["one", "other"]
            precondition(!play() && !play() && launch.epicGame?.app == "one")
            precondition(cloud.state("one").deckTransfer == .moving(up: false, done: 1, total: 2))
            await Task.yield()
            cloud.states["one"] = .init(phase: .ready)
            switch event {
            case "cancel": launch.clear()
            case "switch": cloud.generation += 1
            case "disabled": library.entries[0].enabled = false
            case "background": UIApplication.shared.applicationState = .background
            case "session": library.current = UUID()
            case "conflict": cloud.states["one"]?.verdict = .conflict
            case "failed": cloud.states["one"]?.phase = .failed("offline")
            default: break
            }
            cloud.busy.remove("one")
            try await settled()
            precondition(launches == 2 && cloud.checks == 1)
            precondition((library.error != nil) == (event == "conflict" || event == "failed"))
            if event == "failed" {
                precondition(library.error?.contains(zh ? "游戏未启动" : "game didn't start") == true)
            }
            library.entries[0].enabled = true
            UIApplication.shared.applicationState = .active
            library.current = nil
            library.error = nil
        }
        print("Cloud readout, opt-in, Play, cancellation and account changes passed (\(DeckLanguage.current.rawValue))")
    }
}
