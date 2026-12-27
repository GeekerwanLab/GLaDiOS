# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run on macOS with Xcode: python3 -B Tests/Runtime/library_batch.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
library = (app / "Library.swift").read_text()
importer = (app / "LibraryBCD.swift").read_text()


def extract(start, end="\n    }"):
    i = library.index("    " + start)
    return library[i:library.index(end, i) + len(end)] + "\n"


# Start at the main-queue callback with synthetic inspection results, before or after batching.
queue = importer.index("DispatchQueue.main.async", importer.index("enum BCDLibraryImport {"))
finish = importer[importer.index("\n", queue):importer.index("\n            }", queue)]
save = library[library.index("    func save(_ entry: LibraryEntry)"):library.index("    func remove(_ id: UUID)")]
if "func saveScannedGames(" in library:
    save += extract("func saveScannedGames(")
persist = extract("@discardableResult\n    private func persist(")
source = """
import Foundation
struct LibraryEntry: Codable, Equatable {
    var id = UUID()
    var title: String
    var relativePath: String
    var steamAppID: Int?
    var metadataChecked: Date?
    var folderBytes: Int?
    var graphicsAPI: String?
    var bits: Int?
    var steamMetadataInstall: String?
    var metadataRevision: Int?
}
enum GameRecommendations { static func prepare(_ entry: inout LibraryEntry, new: Bool) {} }
struct LogStore { static let shared = LogStore(); func log(_ line: String) {} }
@main @MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var error: String?
    var readOnly = false, fail = false, writes = 0, publications = 0
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    // Only the atomic write reads file. A regular file cannot contain a child.
    var file: URL { writes += 1; return fail ? url.appendingPathComponent("child") : url }
    var entries = [LibraryEntry(title: "Custom", relativePath: "A")] { didSet { publications += 1 } }
""" + extract("private struct Document:", "\n") + save + persist + """
    func finish(_ found: [LibraryEntry], done: (Int?) -> Void) {
""" + finish + """
    }
    static func main() throws { try shared.check() }

    func check() throws {
        let old = entries
        try JSONEncoder().encode(Document(version: 1, entries: old)).write(to: url)
        let found = ["a", "B", "b", "C"].map { LibraryEntry(title: $0, relativePath: $0) }
        var passed = true
        @MainActor func expect(_ name: String, _ count: Int?, _ attempts: Int, _ expected: [LibraryEntry]) throws {
            writes = 0; publications = 0; error = nil
            var reports: [Int?] = []
            finish(found) { reports.append($0) }
            let saved = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            let ok = reports == [count] && writes == attempts && (error != nil) == (count == nil)
                && publications == ((count ?? 0) > 0 ? 1 : 0) && entries == expected && saved.entries == expected
            print(ok ? "PASS" : "FAIL", name, "reports", reports, "writes", writes, "publications", publications)
            if !ok { passed = false }
        }
        fail = true
        try expect("write failure", nil, 1, old)
        fail = false
        readOnly = true
        try expect("read only", nil, 0, old)
        readOnly = false
        let merged = old + [found[1], found[3]]
        try expect("retry", 2, 1, merged)
        try expect("repeat", 0, 0, merged)
        if !passed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="deck-library-") as tmp:
    test, exe = Path(tmp) / "Batch.swift", Path(tmp) / "batch"
    test.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1",
                    "-whole-module-optimization", "-num-threads", "1", test, "-o", exe], check=True)
    sys.exit(subprocess.run([exe, Path(tmp) / "library.json"], timeout=30).returncode)
