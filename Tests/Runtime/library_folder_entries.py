# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise library cleanup after a folder deletion, without deleting a game folder."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
library = (app / "Library.swift").read_text()
settings = (app / "BCDSettingsLive.swift").read_text()
cleaner = (app / "BCDDriveFolderCleaner.swift").read_text()


def extract(source, start, end="\n    }"):
    i = source.index("    " + start)
    return source[i:source.index(end, i) + len(end)] + "\n"


# Keep the real matcher and atomic writer. Reject only the first attempt so a
# per-entry loop would commit later records and leave a partial result.
batch = "func removeFolderEntries("
swift = """
import Foundation
struct LibraryEntry: Codable, Equatable {
    var id = UUID()
    var title: String, relativePath: String
    var coverFile: String?, desktop: Bool?, steamAppID: Int?
    var config: String?, fastSync: Bool?, semaphoreFastPath: Bool?
    var fpsMode = 1, display: String?, resolution = "", iDeckAutomaticResolution: String?
}
enum BCDDriveFolderCleaner {
""" + extract(cleaner, "private static let tombstonePrefix", "\n") + extract(cleaner, "static func canonicalRelative(") + """
}
@MainActor enum Storage {
""" + extract(settings, "static func removeDeletedFolderEntries(") + """
}
@main @MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static let documents = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let url = URL(fileURLWithPath: "library.json")
    var writes = 0, publications = 0
    var readOnly = false, error: String?
    var entries = [LibraryEntry]() { didSet { publications += 1 } }
    var file: URL {
        writes += 1
        return writes == 1 ? url.appendingPathComponent("child") : url
    }
""" + extract(library, "private struct Document:", "\n") + extract(library, "private var pendingScanIDs", "\n") + \
    extract(library, "private func sameScanFields(") + extract(library, "func remove(_ id: UUID)") + \
    (extract(library, "static let resetRetry =", "\n") if "static let resetRetry =" in library else "") + \
    (extract(library, batch) if batch in library else "") + \
    extract(library, "@discardableResult\n    private func persist(") + r"""
    static func main() throws { try shared.run() }
    func run() throws {
        let fm = FileManager.default, art = Self.documents.appendingPathComponent("bcd-art")
        try fm.createDirectory(at: art, withIntermediateDirectories: true)
        let paths = ["Game/Main", "GAME\\Alt", "Game/Sub/Other", "Game2/Main", "Game/Store", "Game/Desktop"]
        var rows = paths.enumerated().map { LibraryEntry(title: String($0.offset), relativePath: $0.element) }
        rows[4].steamAppID = 2
        rows[5].desktop = true
        rows[5].id = rows[2].id  // Synthetic duplicate: a nonmatching row must still survive.
        let covers = rows.prefix(3).map { $0.id.uuidString + "-1.jpg" }
        for (i, name) in covers.enumerated() {
            rows[i].coverFile = name
            try Data([UInt8(i)]).write(to: art.appendingPathComponent(name))
        }
        rows[3].coverFile = covers[0]
        let pending = [rows[0].id, rows[3].id]
        let before = try JSONEncoder().encode(Document(version: 1, entries: rows, pendingScanIDs: pending))
        try before.write(to: url)
        entries = rows
        pendingScanIDs = Set(pending)
        publications = 0
        precondition(Storage.removeDeletedFolderEntries(relativePath: "Elsewhere").isEmpty && writes == 0)
        for locked in [false, true] {
            readOnly = locked
            let failed = Storage.removeDeletedFolderEntries(relativePath: "Game")
            let data = try Data(contentsOf: url)
            precondition(failed.isEmpty && writes == 1 && publications == 0 && error != nil)
            precondition(entries == rows && data == before && pendingScanIDs == Set(pending))
            for (i, name) in covers.enumerated() {
                let kept = try Data(contentsOf: art.appendingPathComponent(name))
                precondition(kept == Data([UInt8(i)]))
            }
        }
        readOnly = false
        let removed = Storage.removeDeletedFolderEntries(relativePath: "Game")
        let disk = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
        precondition(removed == ["0", "1", "2"] && writes == 2 && publications == 1)
        precondition(entries == Array(rows.suffix(3)) && disk.entries == entries)
        precondition(disk.pendingScanIDs == [rows[3].id] && pendingScanIDs == [rows[3].id])
        precondition(covers.map { fm.fileExists(atPath: art.appendingPathComponent($0).path) } == [true, false, false])
    }
}
"""

with tempfile.TemporaryDirectory(prefix="library-folder-") as tmp:
    main, exe = Path(tmp) / "Probe.swift", Path(tmp) / "check"
    main.write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-j1",
                    "-num-threads", "1", main, "-o", exe], check=True)
    subprocess.run([exe], cwd=tmp, check=True, timeout=30)
