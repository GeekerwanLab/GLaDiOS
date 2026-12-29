// SPDX-License-Identifier: GPL-3.0-only
import Foundation

private extension DispatchSemaphore {
    func takeSignals() -> Int {
        var reads = 0
        while wait(timeout: .now()) == .success { reads += 1 }
        return reads
    }
}

/// Real match, directory traversal and hash code come from the restored app.
enum LibraryModel {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let walks = DispatchSemaphore(value: 0)
    static let matches = DispatchSemaphore(value: 0)
    static var drive: URL {
        precondition(!Thread.isMainThread)
        walks.signal()
        return root
    }
}

enum AutoTune {
    static let enabled = true
    static let off = LibraryModel.root.appendingPathComponent("off")
    static let profile = "café"
    static let saved = GameProfile(windowsPath: profile).url!
        .deletingPathExtension().appendingPathExtension("autotune.json")
    static let reads = DispatchSemaphore(value: 0)
    static let blockNext = DispatchSemaphore(value: 0)
    static let resume = DispatchSemaphore(value: 0)
    static func isOn(_ path: String) -> Bool {
        path != "disabled" && !FileManager.default.fileExists(atPath: off.path)
    }
    static func state(_ path: String) -> State {
        precondition(!Thread.isMainThread && path.utf8.elementsEqual(profile.utf8))
        let status = try! String(contentsOf: saved, encoding: .utf8)
        let blocked = blockNext.wait(timeout: .now()) == .success
        reads.signal()
        if blocked { precondition(resume.wait(timeout: .now() + 5) == .success) }
        return State(status: status)
    }
    struct State { let status: String }
}

struct Game {
    enum Origin { case steam, local }
    let store: Origin
    let id: String
    var progress = 0
    var autoTuned = false
    var recommended = false
}
struct Signal { func send() {} }
final class Cards {
    var touched: [String] = []
    func progress(_ game: Game) { touched.append(game.id) }
}

@main enum Checks {
    @MainActor static func wait(until done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        preconditionFailure("timed out waiting for badges")
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = LibraryModel.root
        defer { try? fm.removeItem(at: root) }
        for i in [1, 2, 3] {
            let bin = root.appendingPathComponent("steamapps/common/Folder\(i)/Game/Binaries/Win64")
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            for name in ["Play.exe", "Client.DLL"] + (i == 2 ? ["Old.DLL"] : []) {
                try Data().write(to: bin.appendingPathComponent(name))
            }
        }
        for name in [AutoTune.profile, "disabled"] {
            let url = GameProfile(windowsPath: name).url!
            precondition(url.lastPathComponent == String(format: "%016llx.cfg", CoverStore.stableHash(name)))
            try Data("found".utf8).write(to: url.deletingPathExtension().appendingPathExtension("autotune.json"))
        }
        let rows = (1...552).map { id in
            DeckSteamBadges.Query(id: "steam.\(id)", appID: id, folder: "C:\\steamapps\\common\\Folder\(id)",
                                  profile: id == 4 ? AutoTune.profile : "disabled", installed: id <= 2)
        }
        // Folder matches must have the same meaning as the restored matcher.
        // An executable skips even a matching App ID. A repeated folder name
        // must still be the Steam common folder, not just a matching suffix.
        let paths = ["C:/other/game.exe", "C:/SteAmApps/Common/Folder11///",
                     "D:\\other\\folder11", "D:\\steamapps\\common\\outer\\folder11",
                     "C:/steamapps/common/folder11/bin", "", "C:/steamapps/common/folder11"]
        let probes = (0..<70).map { i in
            DeckSteamBadges.Query(id: "steam.\(10+i)", appID: 10+i, folder: paths[i % paths.count],
                                  profile: "disabled", installed: false)
        }
        let check = DeckSteamBadges()
        check.refresh(probes) { _ in }
        try await wait { check.cached(probes[0]) != nil }
        for row in probes {
            let matched = GameRecommendations.active.match(windowsPath: row.folder, steamAppID: row.appID,
                                                           fileExists: { _ in false }) != nil
            precondition(check.cached(row)?.recommended == matched)
        }
        check.pause()

        let badges = DeckSteamBadges()
        let saved = rows[3]
        let alternate = DeckSteamBadges.Query(id: saved.id, appID: saved.appID, folder: saved.folder,
                                             profile: "cafe\u{301}", installed: false)
        precondition(saved.profile == alternate.profile && GameProfile.stem(saved.profile) != GameProfile.stem(alternate.profile))
        // Switch between canonically equivalent profiles before and during the first read.
        for duringRead in [false, true] {
            if duringRead { AutoTune.blockNext.signal() }
            badges.refresh([saved]) { _ in fatalError("old profile published") }
            if duringRead { try await wait { AutoTune.reads.takeSignals() == 1 } }
            badges.refresh([alternate]) { _ in fatalError("inherited another profile's badge") }
            if duringRead { AutoTune.resume.signal() }
            try await wait { badges.cached(alternate) != nil }
            precondition(badges.cached(alternate)?.autoTuned == false && badges.cached(saved) == nil)
            badges.pause()
        }
        let store = LibraryStore()
        store.storage = rows.map { Game(store: .steam, id: $0.id) } + [Game(store: .local, id: "steam.1")]
        var updates = 0
        _ = LibraryModel.matches.takeSignals()
        // Simulate a stale rebuild, an identical refresh, and a transfer tick.
        badges.refresh([rows[9]]) { _ in fatalError("stale callback") }
        badges.refresh(rows) { _ in fatalError("superseded callback") }
        badges.refresh(rows) { _ in fatalError("superseded callback") }
        badges.refresh(rows) { changed in
            updates += 1
            store.applySteamBadges(changed)
        }
        store.storage[0].progress = 73
        try await wait { badges.cached(rows[0]) != nil }
        precondition(AutoTune.reads.takeSignals() == 1)
        // Only the two installed games still need the full matcher.
        precondition(LibraryModel.matches.takeSignals() == 2)
        precondition(updates == 1 && store.storage[0].progress == 73)
        precondition(store.storage.filter(\.recommended).map(\.id) == ["steam.1", "steam.10", "steam.11"])
        precondition(store.storage.filter(\.autoTuned).map(\.id) == ["steam.4"])
        precondition(store.deck.touched.count == 4)
        // Even a real leftover .exe cannot make an uninstalled title match.
        precondition(badges.cached(rows[2])?.recommended == false)
        precondition((2...12).contains(LibraryModel.walks.takeSignals()))
        // Change the rules and a switch after a pass has already read both.
        let original = GameRecommendations.active
        var changed = original
        changed.rules = []
        let oldDLL = root.appendingPathComponent("steamapps/common/Folder2/Game/Binaries/Win64/Old.DLL")
        AutoTune.blockNext.signal()
        badges.refresh(rows) { _ in fatalError("superseded in-flight callback") }
        try await wait { AutoTune.reads.takeSignals() == 1 }
        GameRecommendations.install(changed)
        try Data().write(to: AutoTune.off)
        badges.refresh(rows) { store.applySteamBadges($0) }
        AutoTune.resume.signal()
        try await wait { badges.cached(rows[9])?.recommended == false }
        precondition(!store.storage.contains { $0.recommended || $0.autoTuned })
        GameRecommendations.install(original)
        try fm.removeItem(at: AutoTune.off)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { badges.cached(rows[9])?.recommended == true }
        precondition(store.storage[3].autoTuned && !store.storage[1].recommended)
        // File membership is unchanged, but the tuning status and installed files can change.
        try Data("baseline".utf8).write(to: AutoTune.saved)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { !store.storage[3].autoTuned }
        try Data("found".utf8).write(to: AutoTune.saved)
        try fm.removeItem(at: oldDLL)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { store.storage[1].recommended }
        precondition(store.storage[3].autoTuned && store.storage[0].progress == 73)

        // A failed listing isn't an empty directory. Keep the last result, then notice deletion.
        let directory = AutoTune.saved.deletingLastPathComponent()
        precondition(directory.path == root.path || directory.path.hasPrefix(root.path + "/"))
        let held = directory.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try fm.moveItem(at: directory, to: held)
        defer { try? fm.removeItem(at: held) }
        try Data().write(to: directory)
        GameRecommendations.install(changed)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { badges.cached(rows[9])?.recommended == false }
        precondition(store.storage[3].autoTuned && badges.cached(alternate) == nil)
        badges.refresh([alternate]) { _ in fatalError("inherited an unreadable profile") }
        try await wait { badges.cached(alternate) != nil }
        precondition(badges.cached(alternate)?.autoTuned == false)
        try fm.removeItem(at: directory)
        try fm.moveItem(at: held, to: directory)
        GameRecommendations.install(original)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { badges.cached(saved)?.autoTuned == true }
        try fm.removeItem(at: AutoTune.saved)
        badges.refresh(rows) { store.applySteamBadges($0) }
        try await wait { !store.storage[3].autoTuned }
        precondition(store.storage[0].recommended)
        let moved = DeckSteamBadges.Query(id: "steam.1", appID: 1, folder: "C:\\other",
                                         profile: "disabled", installed: true)
        precondition(badges.cached(moved) == nil)
        store.inGame = true
        store.applySteamBadges(["steam.1": .init(recommended: false, autoTuned: true)])
        precondition(store.storage[0].recommended && !store.storage[0].autoTuned)
        try Data("found".utf8).write(to: AutoTune.saved)
        _ = AutoTune.reads.takeSignals()
        AutoTune.blockNext.signal()
        badges.refresh(rows) { _ in fatalError("updated during play") }
        try await wait { AutoTune.reads.takeSignals() == 1 }
        badges.pause()
        AutoTune.resume.signal()
        try await Task.sleep(nanoseconds: 10_000_000)
        precondition(badges.cached(rows[0]) == nil && badges.cached(moved) == nil)
        print("PASS library badges, install-only file walks, refresh, cancellation and progress")
    }
}
