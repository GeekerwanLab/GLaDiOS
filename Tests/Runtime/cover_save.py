# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Runtime/cover_save.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
live, store, page = ((app / (name + ".swift")).read_text()
                     for name in ("BCDGamePageLive", "BCDLiveStore", "BCDGamePage"))


def part(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]


# Real conversion and cleanup, with a deterministic edit at the async boundary.
cover = part(live, "    func setCover(from file:", "    // MARK: Watching the engine")
cleanup = "    static func discardUnusedCover("
remove = part(store, "    func uninstall(_ game:", "        case nil:")
swift = """
import Foundation
import ImageIO
import UniformTypeIdentifiers
""" + part(page, "struct BCDGameError:", "\n}") + """
}
struct LibraryEntry {
    static let desktopID = UUID()
    var id = UUID(), title = "", coverFile: String?, steamAppID: Int?, desktop: Bool?
}
struct BCDGame { var id: UUID? }
@MainActor final class LibraryModel {
    static let shared = LibraryModel(), documents = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var entries = [LibraryEntry](), fail = false
    func save(_ row: LibraryEntry) {
        if !fail { entries = [row] + entries.filter { $0.id != row.id } }
    }
    func remove(_ id: UUID) { if !fail { entries.removeAll { $0.id == id } } }
}
@MainActor enum BCDLiveStore {
""" + (part(store, cleanup, "\n    }") + "\n    }\n" if cleanup in store else "") + """
    static func remove(_ id: UUID) {
""" + remove.split("        case .local(let id)?:")[1] + """
    }
}
@main @MainActor final class Page {
    var interleave: (() -> Void)?
    func entry(for game: BCDGame, readSize: Bool = true) -> LibraryEntry? {
        let rows = LibraryModel.shared.entries
        if let id = game.id { return rows.first { $0.id == id } }
        return rows.first { $0.steamAppID == 42 } ?? LibraryEntry(steamAppID: 42)
    }
""" + part(live, "    private func change(_ game:", "\n    }") + """
    }
    func clear(_ game: BCDGame) {
        switch "storeart" {
""" + part(live, '        case "storeart":', "        case let rem where") + """
        default: break
        }
    }
""" + cover.replace("}.value", "}.value\n        interleave?()", 1) + """
    static func main() async throws {
        let page = Page(), lib = LibraryModel.shared, fm = FileManager.default
        let art = LibraryModel.documents.appendingPathComponent("bcd-art", isDirectory: true)
        try fm.createDirectory(at: art, withIntermediateDirectories: true)
        let file = LibraryModel.documents.appendingPathComponent("pixel.png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try png.write(to: file)
        func files() -> [String] { try! fm.contentsOfDirectory(atPath: art.path) }
        var a = LibraryEntry()
        let old = a.id.uuidString + "-42.jpg", prior = Data("old".utf8)
        try prior.write(to: art.appendingPathComponent(old))
        a.coverFile = old
        let game = BCDGame(id: a.id)
        lib.entries = [a]
        lib.fail = true
        do { try await page.setCover(from: file, for: game); fatalError("reported success") }
        catch is BCDGameError {}
        precondition(files() == [old] && (try? Data(contentsOf: art.appendingPathComponent(old))) == prior)
        lib.fail = false
        page.interleave = { page.clear(game) }
        do { try await page.setCover(from: file, for: game); fatalError("restored cleared cover") }
        catch is BCDGameError {}
        precondition(files().isEmpty && lib.entries[0].coverFile == nil)
        page.interleave = { lib.entries[0].title = "edited" }
        try await page.setCover(from: file, for: game)
        let name = lib.entries[0].coverFile!
        precondition(lib.entries[0].title == "edited" && files() == [name])
        lib.entries.append(LibraryEntry(coverFile: name))
        BCDLiveStore.remove(a.id)
        precondition(files() == [name] && lib.entries.count == 1)
        page.interleave = { lib.save(LibraryEntry(title: "Steam", steamAppID: 42)) }
        try await page.setCover(from: file, for: BCDGame())
        let steam = lib.entries[0]
        precondition(steam.title == "Steam" && steam.coverFile!.hasPrefix(steam.id.uuidString + "-"))
        precondition(files().count == 2 && files().contains(steam.coverFile!) && (try? Data(contentsOf: file)) == png)
        print("cover save passed")
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    source, exe = Path(tmp) / "Cover.swift", Path(tmp) / "cover"
    source.write_text(swift)
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-swift-version", "6", "-parse-as-library",
                    "-j1", "-num-threads", "1", "-whole-module-optimization", source, "-o", exe], check=True)
    subprocess.run([exe], cwd=tmp, timeout=30, check=True)
