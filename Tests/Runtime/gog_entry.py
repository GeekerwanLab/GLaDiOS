# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run on macOS with Xcode: python3 -B Tests/Runtime/gog_entry.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira/BCDGOG"
gog = (app / "BCDGOG.swift").read_text()
install = (app / "BCDGOGInstall.swift").read_text()
library = (app.parent / "Library.swift").read_text()
metadata = library.split("struct LibraryEntry: Codable, Identifiable {", 1)[1].split("    var id = UUID()", 1)[0]


def block(source, start, end="\n    }"):
    i = source.index(start)
    return source[i:source.index(end, i) + len(end)] + "\n"


def after_line(start, end):
    i = gog.index("\n", gog.index(start)) + 1
    return gog[i:gog.index(end, i)]


# Some restored libraries retain unfinished scan IDs when an unrelated entry is saved.
model = block(library, "    private struct Document:", "\n")
persist = block(library, "    private func persist(")
if "Self.resetRetry" in persist:
    model += block(library, "    static let resetRetry =", "\n")
if "pendingScanIDs" in persist:
    model += block(library, "    private var pendingScanIDs =", "\n") + block(library, "    private func sameScanFields(")
    fields = block(library, "    var resolution = ")
    for field in ("iDeckAutomaticResolution:", "display:", "fpsMode =", "fastSync:", "semaphoreFastPath:", "config:"):
        fields += block(library, "    var " + field, "\n")
    metadata += fields.replace("ResolutionChoices.defaultValue", '"1280x720"')


# The callback stands in for the suspended finishUpdate. Older builds have no local guard.
state = after_line("private var requested:", '    let store = "gog"')
enter = after_line("if let old = installs[id],", "            var record = try await")
play = block(gog, "    func playEntry(").replace("queue.job(key(id))", "jobs[id]")
# Keep the actual update call as well as the field merge, including in older builds.
call = after_line("try BCDGOGInstall.finishUpdate(", "            try BCDGOGInstall.save(").split("\n", 1)[1]
source = "import Foundation\n" + block(install, "struct BCDGOGPlayTask:", "\n}") + r'''
struct Root: Codable {
    var folder = "Local"
    func windowsPath(_ game: String, _ sub: String) -> String { "C:\\Local\\" + game + "\\" + sub }
}
struct BCDGOGInstallRecord: Codable {
    var root = Root(), folder = "Sample", title = "Game", windowsFolder = "C:\\Local\\Sample"
    var hostFolder: URL? = URL(fileURLWithPath: CommandLine.arguments[1])
    var productID = "1", buildID = "a", bytes: Int64 = 100
''' + block(install, "    var play: BCDGOGPlayTask?", "    var entryID: UUID?") + '''
}
struct LibraryEntry: Codable {''' + metadata + '''    var id = UUID()
    var title: String, relativePath: String, bits: Int
    var arguments = ""
    var workingDirectory: String?, launchMode: String?, folderBytes: Int64?
}
// The in-game menu compares complete library entries.
extension LibraryEntry: Equatable {}
enum BCDGOGInstall {
''' + block(install, "    static func launch(") + block(install, "    static func recordsFolder(", "\n") \
    + block(install, "    static func save(") + '''
}
struct BCDGOGPlayRefusal: Error { var message: String }
enum BCDGOGError { case noPlayTask; var errorDescription: String? { "no task" } }
enum BCDContentLog { static func write(_ s: String) {} }
@main @MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    var file = LibraryModel.folder.appendingPathComponent("Library.json")
    var entries: [LibraryEntry] = []
    var installs: [String: BCDGOGInstallRecord] = [:]
    var error: String?, readOnly = false
    static func inspect(_ url: URL) throws -> LibraryEntry { throw CocoaError(.fileNoSuchFile) }
    func save(_ entry: LibraryEntry) { _ = persist([entry]) }
''' + model + persist \
    + block(gog, "    private func makeEntry(") + play + state + '''
    struct Job {
        enum Phase { case active, finishing }
        let state = Phase.active, phase = Phase.finishing
        var progress: Job { self }
    }
    var jobs: [String: Job] = [:]
    func canPlay(_ id: String) -> Bool { (try? playEntry(id).get()) != nil }
    func merge(_ old: BCDGOGInstallRecord, _ record: inout BCDGOGInstallRecord,
               id: String = "1", during: () -> Void = {}) {
''' + enter + '''        during()
''' + call + '''
    }
    func reload() throws -> BCDGOGInstallRecord {
        entries = try JSONDecoder().decode(Document.self, from: Data(contentsOf: file)).entries
        let url = BCDGOGInstall.recordsFolder(Self.folder).appendingPathComponent("1.json")
        let record = try JSONDecoder().decode(BCDGOGInstallRecord.self, from: Data(contentsOf: url))
        installs["1"] = record
        return record
    }
    func unavailable(_ old: BCDGOGInstallRecord, _ target: BCDGOGInstallRecord) throws -> BCDGOGInstallRecord {
        entries = []
        readOnly = true
        var update = old
        update.play = target.play
        update.buildID = target.buildID
        merge(old, &update)
        readOnly = false
        try BCDGOGInstall.save(update, base: Self.folder)
        return try reload()
    }
    static func main() throws { try shared.check() }
    func check() throws {
        var passed = true
        func expect(_ name: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", name)
            if !ok { passed = false }
        }
        var old = BCDGOGInstallRecord(play: .init(path: "a.exe", arguments: "", workingDirectory: "", category: "launcher"))
        makeEntry(&old)
        let first = entries[0]
        expect("fresh", first.launchMode == "desktop" && first.workingDirectory == old.windowsFolder)
        entries[0].arguments = "-windowed"
        entries[0].workingDirectory = nil
        entries[0].launchMode = nil
        var repair = old
        repair.bytes = 123
        installs = ["1": old, "2": old]
        jobs["1"] = Job()
        expect("finishing", !canPlay("1"))
        merge(old, &repair) {
            jobs["1"] = nil
            expect("cancelled while finishing", !canPlay("1"))
            expect("other game", canPlay("2"))
        }
        expect("finished", canPlay("1"))
        let edited = entries[0]
        expect("identity and size", edited.id == first.id && edited.folderBytes == 123)
        expect("repair", edited.arguments == "-windowed" && edited.workingDirectory == nil && edited.launchMode == nil)
        entries = [first]
        var newer = old
        newer.buildID = "b"
        newer.play = .init(path: "b.exe", arguments: "-vendor", workingDirectory: "next", category: "game")
        merge(old, &newer)
        let changed = entries[0]
        do {
            let data = try JSONEncoder().encode(changed)
            let copy = try JSONDecoder().decode(LibraryEntry.self, from: data)
            expect("equal decoded launch defaults", copy == changed)
            var fields = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let defaults = fields.removeValue(forKey: "gogDefaults") as? [String: String] ?? [:]
            func decoded(_ value: Any?) throws -> LibraryEntry {
                var entry = fields
                entry["gogDefaults"] = value
                return try JSONDecoder().decode(LibraryEntry.self, from: JSONSerialization.data(withJSONObject: entry))
            }
            let legacy = try decoded(nil), empty = try decoded(NSNull())
            expect("missing and null defaults", legacy == empty && legacy != changed)
            for key in ["productID", "previousBuildID", "path", "arguments", "workingDirectory", "category"] {
                var edited = defaults
                edited[key] = "\\u{e9}"
                let composed = try decoded(edited)
                edited[key] = "e\\u{301}"
                let decomposed = try decoded(edited)
                expect("byte-exact " + key, composed != changed && composed != decomposed)
            }
        }
        expect("updated program and arguments", changed.relativePath == "Local/Sample/b.exe" && changed.arguments == "-vendor")
        expect("updated folder and mode", changed.workingDirectory == old.root.windowsPath(old.folder, "next") && changed.launchMode == nil)
        entries[0].arguments = ""
        entries[0].launchMode = "desktop"
        var next = newer
        next.play?.workingDirectory = ""
        merge(newer, &next)
        let mixed = entries[0]
        expect("mixed choices", mixed.arguments == "" && mixed.launchMode == "desktop" && mixed.workingDirectory == old.windowsFolder)
        // The very first update sees an empty, unreadable library and cannot rebuild the linked entry.
        do {
            save(first)
            let pending = try unavailable(old, newer)
            expect("initial unavailable", pending.entryID == first.id && pending.play == newer.play &&
                   entries[0].relativePath == first.relativePath && !canPlay("1"))
            var retry = pending
            merge(pending, &retry)
            try BCDGOGInstall.save(retry, base: Self.folder)
            _ = try reload()
            let fixed = try playEntry("1").get()
            expect("initial unavailable repair", fixed.id == first.id && fixed.relativePath == changed.relativePath &&
                   fixed.arguments == changed.arguments && fixed.workingDirectory == changed.workingDirectory &&
                   fixed.launchMode == changed.launchMode)
        }
        for manual in [false, true] {
            save(first)
            var record = old
            for _ in 0..<2 {
                let previous = record, writable = file
                record.play = newer.play
                record.buildID = newer.buildID
                file = writable.appendingPathComponent("blocked") // A file cannot be a directory.
                error = nil
                merge(previous, &record)
                file = writable
                try BCDGOGInstall.save(record, base: Self.folder)
                record = try reload()
                expect("stale entry blocked", error != nil && record.play == newer.play &&
                       entries[0].relativePath == first.relativePath && !canPlay("1"))
            }
            let waiting = record
            entries = []
            readOnly = true
            expect("rebuild refused", !canPlay("1") && installs["1"]?.entryID == first.id)
            record = try reload()
            expect("rebuild kept link", record.entryID == first.id && !canPlay("1"))
            entries = []
            merge(waiting, &record)
            try BCDGOGInstall.save(record, base: Self.folder)
            readOnly = false
            record = try reload()
            expect("repair kept link", record.entryID == first.id && !canPlay("1"))
            if manual { entries[0].arguments = "-mine"; save(entries[0]) }
            let previous = record
            merge(previous, &record)
            try BCDGOGInstall.save(record, base: Self.folder)
            record = try reload()
            let fixed = try playEntry("1").get()
            expect("repair after reload", fixed.id == first.id && fixed.relativePath == changed.relativePath &&
                   fixed.arguments == (manual ? "-mine" : "-vendor") &&
                   fixed.workingDirectory == changed.workingDirectory && fixed.launchMode == nil)
            var third = record
            third.play = .init(path: "c.exe", arguments: "-third", workingDirectory: "", category: "launcher")
            merge(record, &third)
            expect("next update", entries[0].arguments == (manual ? "-mine" : "-third") &&
                   entries[0].workingDirectory == old.windowsFolder && entries[0].launchMode == "desktop")
            installs["1"] = waiting
            entries = []
            let rebuilt = try playEntry("1").get()
            let linked = try reload()
            expect("rebuild after recovery", rebuilt.id != first.id && linked.entryID == rebuilt.id &&
                   rebuilt.arguments == "-vendor" && canPlay("1"))
        }
        // Reverse failure: the entry is new but the installed record on disk is still old.
        for manual in [false, true] {
            try BCDGOGInstall.save(old, base: Self.folder)
            var original = first, reverse = newer
            if manual {
                original.arguments = changed.arguments
                original.workingDirectory = changed.workingDirectory
                original.launchMode = changed.launchMode
                reverse.play = .init(path: "b.exe", arguments: "-other", workingDirectory: "", category: "launcher")
            }
            save(original)
            merge(old, &reverse)
            do { try BCDGOGInstall.save(reverse, base: file); expect("record write failed", false) } catch {}
            let prior = try reload(), second = entries[0]
            expect("identical visible launch", prior.play == old.play && second.arguments == "-vendor" &&
                   second.workingDirectory == changed.workingDirectory && second.launchMode == nil)
            var third = prior
            third.buildID = "c"
            third.play = .init(path: "c.exe", arguments: "-third", workingDirectory: "", category: "launcher")
            merge(prior, &third)
            expect("skip record retry", entries[0].arguments == (manual ? "-vendor" : "-third") &&
                   entries[0].workingDirectory == (manual ? changed.workingDirectory : old.windowsFolder) &&
                   entries[0].launchMode == (manual ? nil : "desktop"))
            save(second)
            merge(prior, &reverse)
            try BCDGOGInstall.save(reverse, base: Self.folder)
            _ = try reload()
            let restored = try playEntry("1").get()
            expect("record retry", restored.arguments == "-vendor" && restored.workingDirectory == changed.workingDirectory &&
                   restored.launchMode == nil)
        }
        // No repair is needed if the original entry is already current, including manual choices.
        for manual in [false, true] {
            var original = first, same = old
            if manual { original.arguments = "-mine"; same.buildID = "new-build" }
            save(original)
            _ = try unavailable(old, same)
            if !manual {
                expect("missing program refused", !canPlay("1"))
                try Data().write(to: Self.folder.appendingPathComponent("a.exe"))
            }
            let ready = try? playEntry("1").get()
            _ = try reload()
            expect("unchanged entry recovered", ready?.id == first.id && ready?.arguments == original.arguments && canPlay("1"))
        }
        // Only the library received B. Then only the install record receives the next task.
        save(first)
        try BCDGOGInstall.save(old, base: Self.folder)
        var alternate = newer
        alternate.play?.path = "a.exe"
        merge(old, &alternate)
        do { try BCDGOGInstall.save(alternate, base: file); expect("record write failed", false) } catch {}
        let receipt = try reload(), second = entries[0]
        _ = try unavailable(receipt, old)
        expect("same program with stale defaults refused", !canPlay("1"))
        for manual in [false, true] {
            var edited = second, third = newer
            if manual {
                edited.arguments = first.arguments
                edited.workingDirectory = first.workingDirectory
                edited.launchMode = first.launchMode
            }
            save(edited)
            third.buildID = "c"
            third.play = .init(path: "c.exe", arguments: "-third", workingDirectory: "third", category: "game")
            let pending = try unavailable(receipt, third)
            var retry = pending
            merge(pending, &retry)
            try BCDGOGInstall.save(retry, base: Self.folder)
            _ = try reload()
            let fixed = try? playEntry("1").get()
            expect("alternating failures", fixed?.id == first.id && fixed?.relativePath == "Local/Sample/c.exe" &&
                   fixed?.arguments == (manual ? first.arguments : "-third") &&
                   fixed?.workingDirectory == (manual ? first.workingDirectory : old.root.windowsPath(old.folder, "third")) &&
                   fixed?.launchMode == (manual ? first.launchMode : nil))
        }
        if !passed { exit(1) }
    }
}
'''
with tempfile.TemporaryDirectory(prefix="deck-gog-") as tmp:
    test, exe = Path(tmp) / "Entry.swift", Path(tmp) / "entry"
    test.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1", "-whole-module-optimization", "-num-threads", "1",
                    test, "-o", exe], check=True)
    sys.exit(subprocess.run([exe, tmp], timeout=30).returncode)
