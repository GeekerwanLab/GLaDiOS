#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Count size lookups in restored Steam entries and game details with a synthetic install."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
library = (app / "Library.swift").read_text()
page = (app / "BCDGamePageLive.swift").read_text()


def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]


# Only the initial option lookups belong to opening the page. No launch or background work.
def lookup(method):
    body = part(page, "    private func " + method + "(", "\n    }")
    return part(body, "entry(for: game", "),") + ")"


details = part(page, "        guard game.state.isInstalled", "            if settings {")
fixture = """
import Foundation
struct DockGame {
    var id = 42, name = "Game", library = "lib", installDir = "game", mac = true
    var deckMacDiskBytes: Int64? = 100
}
struct LibraryEntry {
    var title: String, relativePath: String, bits: Int
    var steamAppID: Int?, folderBytes: Int64?
    var id = UUID(), arguments = ""
}
@MainActor enum SteamInstallFiles {
    static var size: Int64? = 200
    static var reads = 0
    static func sizeOnDisk(appID: Int, steamApps: URL) -> Int64? { reads += 1; return size }
}
@MainActor final class LibraryModel {
    static let shared = LibraryModel(), drive = URL(fileURLWithPath: "/fixture")
    var entries: [LibraryEntry] = [], readOnly = false
    func save(_ entry: LibraryEntry) { entries = [entry] }
""" + part(library, "    func steamEntry(_ game:", "    /// A Steam game was uninstalled:") + """
}
struct BCDGame {
    let id = 42, title = "Game", isInstalled = true
    var size: Int64?
    var state: Self { self }
}
enum BCDLiveID {
    case steam(Int)
    static func parse(_ id: Int) -> Self? { .steam(id) }
}
@MainActor final class SteamGamesModel {
    static let shared = SteamGamesModel()
    var games = [DockGame()]
    func game(_ id: Int) -> Int { id }
}
enum DeckMacPorts {
    static func installed(_ row: DockGame, owned: Int) -> Bool { row.mac }
    static func details(_ row: DockGame, bytes: Int64?, into d: inout Int64?) { d = bytes }
}
@main @MainActor struct Page {
""" + part(page, "    func entry(for game:", "        case .local(") + """
        case nil: return nil
        }
    }
""" + part(page, "    private func change(_ game:", "\n    }") + """
    }
    func size(_ game: BCDGame) -> Int64? {
        var d: Int64?
        let id: Int? = game.id, steam = SteamGamesModel.shared
""" + part(details, "        guard game.state.isInstalled", "        if let id, let owned =") + \
    details[details.index("        if ", details.index("d.deckEdition = version")):] + """
            precondition(id == game.id)
            return d
        }
        return entry.folderBytes
    }
    func options(_ game: BCDGame) {
        _ = """ + lookup("resolveProgram") + """
        _ = """ + lookup("readDockOptions") + """
    }
    static func main() {
        let lib = LibraryModel.shared, steam = SteamGamesModel.shared, page = Page(), game = BCDGame()
        let install = steam.games[0]
        func reads(_ count: Int) {
            precondition(SteamInstallFiles.reads == count, "expected \\(count), read \\(SteamInstallFiles.reads)")
            SteamInstallFiles.reads = 0
        }
        lib.upsertSteam(install, title: "First")
        precondition(lib.entries[0].folderBytes == 200)
        reads(1)
        let id = lib.entries[0].id
        lib.entries[0].arguments = "-manual"
        SteamInstallFiles.size = 300
        lib.upsertSteam(install, title: "Update")
        precondition(lib.entries[0].folderBytes == 300 && lib.entries[0].id == id)
        reads(1)
        SteamInstallFiles.size = nil
        lib.upsertSteam(install, title: "Retry")
        precondition(lib.entries[0].folderBytes == 300 && lib.entries[0].arguments == "-manual")
        reads(1)
        lib.entries = []
        lib.readOnly = true
        lib.upsertSteam(install, title: "Ignored")
        precondition(lib.entries.isEmpty)
        reads(0)
        lib.readOnly = false
        SteamInstallFiles.size = 400
        page.options(game)
        for _ in 1...3 { precondition(page.size(game) == 100) }
        reads(0)
        steam.games[0].mac = false
        precondition(page.size(game) == 400)
        reads(1)
        steam.games[0].mac = true
        steam.games[0].deckMacDiskBytes = nil
        precondition(page.size(game) == 400)
        reads(1)
        steam.games = [install]
        page.change(game) { $0.arguments = "-new" }
        precondition(lib.entries[0].folderBytes == 400 && lib.entries[0].arguments == "-new")
        reads(1)
        print("PASS Steam entry sizes and details")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="gladios-steam-size-") as tmp:
    source, exe = Path(tmp) / "Size.swift", Path(tmp) / "check"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    "-j1", source, "-o", exe], check=True)
    subprocess.run([exe], timeout=10, check=True)
