// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Real match, directory traversal and hash code come from the restored app.
enum LibraryModel {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static let walks = DispatchSemaphore(value: 0)
    static func takeWalks() -> Int {
        var reads = 0
        while walks.wait(timeout: .now()) == .success { reads += 1 }
        return reads
    }
    static var drive: URL {
        precondition(!Thread.isMainThread)
        walks.signal()
        return root
    }
}

enum AutoTune {
    static let enabled = true
    static func isOn(_ path: String) -> Bool { path != "disabled" }
    static func state(_ path: String) -> State {
        precondition(!Thread.isMainThread && path == "saved")
        return State()
    }
    struct State { let status = "found" }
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
        for name in ["saved", "disabled"] {
            let url = GameProfile(windowsPath: name).url!
            precondition(url.lastPathComponent == String(format: "%016llx.cfg", CoverStore.stableHash(name)))
            try Data().write(to: url.deletingPathExtension().appendingPathExtension("autotune.json"))
        }
        let rows = (1...552).map { id in
            DeckSteamBadges.Query(id: "steam.\(id)", appID: id, folder: "C:\\steamapps\\common\\Folder\(id)",
                                  profile: id == 4 ? "saved" : "disabled", installed: id <= 2)
        }
        let badges = DeckSteamBadges()
        let store = LibraryStore()
        store.storage = rows.map { Game(store: .steam, id: $0.id) } + [Game(store: .local, id: "steam.1")]
        var updates = 0
        // Simulate a stale rebuild, an identical refresh, and a transfer tick.
        badges.refresh([rows[9]]) { _ in fatalError("stale callback") }
        for _ in 0..<3 {
            badges.refresh(rows) { changed in
                updates += 1
                store.applySteamBadges(changed)
            }
        }
        store.storage[0].progress = 73
        for _ in 0..<500 where badges.cached(rows[0]) == nil {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        precondition(updates == 1 && store.storage[0].progress == 73)
        precondition(store.storage.filter(\.recommended).map(\.id) == ["steam.1", "steam.10", "steam.11"])
        precondition(store.storage.filter(\.autoTuned).map(\.id) == ["steam.4"])
        precondition(store.deck.touched.count == 4)
        // Even a real leftover .exe cannot make an uninstalled title match.
        precondition(badges.cached(rows[2])?.recommended == false)
        precondition((2...12).contains(LibraryModel.takeWalks()))
        let moved = DeckSteamBadges.Query(id: "steam.1", appID: 1, folder: "C:\\other",
                                         profile: "disabled", installed: true)
        precondition(badges.cached(moved) == nil)
        store.inGame = true
        store.applySteamBadges(["steam.1": .init(recommended: false, autoTuned: true)])
        precondition(store.storage[0].recommended && !store.storage[0].autoTuned)
        badges.refresh([moved]) { _ in fatalError("updated during play") }
        badges.pause()
        try await Task.sleep(nanoseconds: 10_000_000)
        precondition(badges.cached(rows[0]) == nil && badges.cached(moved) == nil)
        print("PASS library badges, install-only file walks, refresh, cancellation and progress")
    }
}
