#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise both restored store adapters against a library that can refuse writes."""
from pathlib import Path
import subprocess
import sys
import tempfile


def make_entry(text):
    start = text.index("    private func makeEntry(_ record:")
    return text[start:text.index("\n    }", start)] + "\n    }\n"


app = Path(sys.argv[1]) / "app/Madeira"
gog = (app / "BCDGOG/BCDGOG.swift").read_text()
epic = (app / "BCDEpic/BCDEpicDriver.swift").read_text()
start = epic.index("        let existing = record.entryID.flatMap", epic.index("func playEntry("))
refresh = epic[start:epic.index("        try? BCDEpicInstall.save(record,", start)]
fixture = """
import Foundation

struct LibraryEntry {
    let id = UUID()
    var title: String
    var relativePath: String
    var bits: Int
    var arguments = ""
    var workingDirectory = ""
    var launchMode: String?
    var folderBytes: Int64?
}
struct BCDGOGInstallRecord {
    var title = "GOG"
    var bytes: Int64 = 1
    var entryID: UUID?
    let hostFolder = URL(string: "file:///fixture/gog")
    let play: (path: String, workingDirectory: String)? = ("a.exe", "")
}
struct BCDEpicInstallRecord {
    var title = "Epic"
    var bytes: Int64 = 2
    var entryID: UUID?
    let hostFolder = URL(string: "file:///fixture/epic")
    let launchPath = "b.exe"
    var arguments = "-prior"
}
enum BCDGOGInstall {
    static func launch(_ record: BCDGOGInstallRecord, play: (path: String, workingDirectory: String),
                       program: String, working: String)
        -> (relativePath: String, arguments: String, workingDirectory: String, launchMode: String?) {
        (program, "", working, nil)
    }
}
enum BCDEpicInstall {
    static func launch(_ record: BCDEpicInstallRecord) -> (relativePath: String, arguments: String) {
        (record.launchPath, "-auto")
    }
}
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var entries = [LibraryEntry]()
    var readOnly = true
    static func inspect(_ url: URL) throws -> LibraryEntry { throw CocoaError(.fileNoSuchFile) }
    func save(_ entry: LibraryEntry) {
        guard !readOnly else { return }
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry }
        else { entries.append(entry) }
    }
""" + make_entry(gog) + make_entry(epic) + """
    func refreshEpic(_ record: inout BCDEpicInstallRecord) {
""" + refresh + """    }
    func run() {
        var checks = 0
        var failures = 0
        func check(_ label: String, _ pass: Bool) {
            print(pass ? "PASS" : "FAIL", label)
            checks += 1
            if !pass { failures += 1 }
        }
        for restoring in [true, false] {
            let mode = restoring ? "restore" : "first"
            let oldGOG: UUID? = restoring ? UUID() : nil
            let oldEpic: UUID? = restoring ? UUID() : nil
            var gog = BCDGOGInstallRecord(entryID: oldGOG)
            var epic = BCDEpicInstallRecord(entryID: oldEpic)
            entries = []
            readOnly = true
            makeEntry(&gog)
            makeEntry(&epic)
            check(mode + "-gog-refused", gog.entryID == oldGOG)
            check(mode + "-epic-refused", epic.entryID == oldEpic && epic.arguments == "-prior")
            readOnly = false
            makeEntry(&gog)
            makeEntry(&epic)
            check(mode + "-gog-linked", entries.count == 2 && entries.first?.id == gog.entryID)
            check(mode + "-epic-linked", entries.count == 2 && entries.last?.id == epic.entryID
                  && epic.arguments == "-auto" && entries.last?.arguments == epic.arguments)
        }
        var saved = LibraryEntry(title: "Epic", relativePath: "b.exe", bits: 64, arguments: "-prior")
        var record = BCDEpicInstallRecord(entryID: saved.id)
        // Another game already has the new default. Its arguments must not confirm this save.
        entries = [saved, LibraryEntry(title: "Other", relativePath: "c.exe", bits: 64, arguments: "-auto")]
        readOnly = true
        refreshEpic(&record)
        check("epic-refresh-refused", record.arguments == "-prior" && entries.first?.arguments == "-prior")
        readOnly = false
        refreshEpic(&record)
        check("epic-refresh-retry", record.arguments == "-auto" && entries.first?.arguments == "-auto")
        saved.arguments = "-manual"
        entries = [saved]
        record.arguments = "-prior"
        refreshEpic(&record)
        check("epic-manual", record.arguments == "-prior" && entries.first?.arguments == "-manual")
        print(checks, "checks,", failures, "failed")
        if failures != 0 { exit(1) }
    }
}
LibraryModel.shared.run()
"""

with tempfile.TemporaryDirectory(prefix="store-link-") as tmp:
    source, exe = Path(tmp) / "main.swift", Path(tmp) / "store-link"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-whole-module-optimization",
                    "-j1", "-num-threads", "1", source, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], timeout=15).returncode)
