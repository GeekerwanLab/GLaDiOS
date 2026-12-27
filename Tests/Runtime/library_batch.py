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


def span(unit, first, last):
    text = (app / (unit + ".swift")).read_text()
    start = text.index(first)
    return text[start:text.index(last, start + len(first))]


# Run the host's matcher, recommendation policy and file writes with isolated preferences.
policy = "GameRecommendationsApply"
recommendations = """
@MainActor final class UserDefaults {
    static let standard = UserDefaults()
    var values = [String: Any]()
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
}
enum DisplayMode: String { case fit }
enum ResolutionChoices { static let screen720Value: String? = nil }
@MainActor struct GameProfile {
    static var reject = false
    static var rejectPath: String?
    let windowsPath: String
    var url: URL? { URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathExtension(windowsPath) }
""" + span("GameProfiles", "    var text: String {", "    /// key -> value") + "}\n"
recommendations = recommendations.replace("nonmutating set {", "nonmutating set {\n            if Self.reject || Self.rejectPath == windowsPath { return }")
recommendations += "@MainActor " + span("LibraryPrefs", "enum LibraryPrefs {", "    static func screenLabel(")
recommendations += span("LibraryPrefs", "    private static func dict<", "    /// FNV-1a") + "}\n"
recommendations += "enum CoverStore {\n" + span("GameFiles", "    static func stableHash(", "    private static func url(") + "}\n"
recommendations += span("GameRecommendations", "struct GameRecommendation: Equatable", "    /// A short list") + "}\n"
recommendations += span("GameRecommendationsList", "struct GameRecommendationMatch:", "/// The switches")
recommendations += span("GameRecommendationsList", "struct GameRecommendationList {", "// MARK: - Reading JSON")
# Keep the complete matcher after steamCommonFolder, including any Steam index declarations.
matcher = (app / "GameRecommendations.swift").read_text()
recommendations += """
@MainActor enum GameRecommendations {
    static var rule: GameRecommendation?
    static var active = GameRecommendationList.empty
    static var lookups = 0
    nonisolated static let standardID = "standard"
    nonisolated static let smallRAMDevice = false
    static func recommendation(windowsPath: String, steamAppID: Int?) -> GameRecommendation? {
        lookups += 1
        return active.match(windowsPath: windowsPath, steamAppID: steamAppID, fileExists: { path in
            let file = path.split(separator: "\\\\").last!
            return FileManager.default.fileExists(atPath: CommandLine.arguments[1] + "." + file)
        }) ?? rule
    }
    nonisolated """ + matcher[matcher.index("static func steamCommonFolder("):]
recommendations += span(policy, "extension GameRecommendations {", "    /// The recommendation for a game in drive_c:")
recommendations += span(policy, "    static func recommendation(for entry:", "    /// A madeira-bcd home screen game")
recommendations += span(policy, "    static func followsList(", "    /// The question before a reset.")
recommendations += span(policy, "    private static func due(", "    private static func clear(")
recommendations += span(policy, "    private static func takeEntryFields(", "    /// Whether a C:") + "}\n"

# Start at the main-queue callback with synthetic inspection results, before or after batching.
queue = importer.index("DispatchQueue.main.async", importer.index("enum BCDLibraryImport {"))
finish = importer[importer.index("\n", queue):importer.index("\n            }", queue)]
save = library[library.index("    func save(_ entry: LibraryEntry)"):library.index("    func remove(_ id: UUID)")]
if "func saveScannedGames(" in library:
    save += extract("func saveScannedGames(")
persist = extract("@discardableResult\n    private func persist(")
pending = load_pending = ""
if "private var pendingScanIDs" in library:
    if "private var pendingScanIDs" not in save:
        pending = extract("private var pendingScanIDs", "\n") + extract("private func sameScanFields(")
    load_pending = extract("            pendingScanIDs = Set(doc.", "\n")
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
    var windowsPath: String { relativePath }
    var desktop: Bool?
    var config: String?
    var fastSync: Bool?
    var semaphoreFastPath: Bool?
    var fpsMode = 1
    var resolution = "1280x720" { didSet { iDeckAutomaticResolution = nil } }
    var iDeckAutomaticResolution: String? = "1280x720"
    var display: String?
}
struct LogStore {
    enum Level { case normal, error }
    static let shared = LogStore()
    func log(_ line: String, level: Level = .normal) {}
}
""" + recommendations + """
@main @MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var error: String?
    var readOnly = false, fail = false, writes = 0, publications = 0
    let url = URL(fileURLWithPath: CommandLine.arguments[1])
    // Only the atomic write reads file. A regular file cannot contain a child.
    var rejectSecond = false
    var beforeFirstWrite: (() -> Void)?
    var file: URL {
        writes += 1
        if writes == 1 { beforeFirstWrite?() }
        return fail || (rejectSecond && writes == 2) ? url.appendingPathComponent("child") : url
    }
    var entries = [LibraryEntry(title: "Custom", relativePath: "A")] { didSet { publications += 1 } }
""" + extract("private struct Document:", "\n") + pending + extract("private func applyRecommendations(") + save + persist + """
    func reopen() throws {
        let doc = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
""" + load_pending + """
        entries = doc.entries
        applyRecommendations()
    }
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

        func disk() throws -> [LibraryEntry] {
            try JSONDecoder().decode(Document.self, from: Data(contentsOf: url)).entries
        }
        @MainActor func scan(_ games: [LibraryEntry]) -> Int? {
            var count: Int?
            finish(games) { count = $0 }
            return count
        }
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", name)
            if !ok { passed = false }
        }
        let rule = GameRecommendation(id: "test", title: "Sample", version: 1, config: "mode = 1", avx: true,
                                      fastSync: true, semaphoreFastPath: true, fpsMode: 3, resolution: "1600x900")
        GameRecommendations.rule = rule
        let games = ["D", "E", "F"].map { LibraryEntry(title: $0, relativePath: $0) }
        let profiles = games.map { GameProfile(windowsPath: $0.windowsPath) }
        // A hand-written file can match the recommendation exactly without an applied mark.
        profiles[2].text = rule.fileText
        let prefs = UserDefaults.standard
        let before = try Data(contentsOf: url)
        for locked in [true, false] {
            fail = !locked
            readOnly = locked
            let result = scan(games)
            let unchanged = try Data(contentsOf: url) == before
            check(locked ? "read-only recommendations" : "write failure recommendations",
                  result == nil && unchanged && prefs.values.isEmpty && profiles[0].text.isEmpty
                  && profiles[1].text.isEmpty && profiles[2].text == rule.fileText)
        }
        readOnly = false
        fail = false
        writes = 0; publications = 0
        GameRecommendations.lookups = 0
        let added = scan(games)
        check("one lookup per static rule", GameRecommendations.lookups == games.count)
        let saved = try disk()
        let marks = prefs.dictionary(forKey: "madeira.recommended.applied") as? [String: String]
        check("recommended after retry", added == 3 && saved == entries && writes == 2 && publications == 1
              && saved.suffix(3).map { $0.fastSync } == [true, true, nil]
              && profiles.allSatisfy { $0.text == rule.fileText }
              && games.map { LibraryPrefs.avx($0.windowsPath) } == [true, true, false]
              && marks?.count == 3 && marks?["f"] == "")
        profiles[0].text = "custom = keep"
        check("repeat keeps manual edits", scan(games) == 0 && profiles[0].text == "custom = keep\\n")

        // Refuse the profile write itself after a normal read. Later the first player
        // supplies their own file, while the other two games still need recommendations.
        entries = []
        let pending = ["G", "H", "I", "J"].map { LibraryEntry(title: $0, relativePath: $0) }
        let manual = GameProfile(windowsPath: "G")
        GameProfile(windowsPath: "J").text = rule.fileText
        GameProfile.reject = true
        writes = 0; publications = 0
        let accepted = scan(pending)
        let raw = try disk()
        check("profile refusal keeps original fields", accepted == 4 && writes == 1 && publications == 1
              && entries == pending && raw == pending && manual.text.isEmpty && !LibraryPrefs.avx("G"))
        GameProfile.reject = false
        manual.text = "manual = keep"
        check("repeat after profile refusal", scan(pending) == 0 && entries == pending)
        try reopen()
        let reopened = try disk()
        check("manual after recovery", reopened == entries && reopened.first == pending.first
              && manual.text == "manual = keep\\n" && !LibraryPrefs.avx("G")
              && reopened.map { $0.fastSync } == [nil, true, true, nil])

        // H is an older entry. Keep its explicit settings despite its unchanged recommended file.
        var earlier = pending[1]
        earlier.fastSync = false
        earlier.fpsMode = 2
        save(earlier)

        // K and L got their files and marks, M still has neither. Only the first
        // library write succeeds. The player edits L before reopening the library.
        let tail = ["K", "L", "M"].map { LibraryEntry(title: $0, relativePath: $0) }
        writes = 0; publications = 0; error = nil; rejectSecond = true
        GameProfile.rejectPath = "M"
        let registered = scan(tail)
        let committed = try disk()
        check("second library write refused", registered == 3 && writes == 2 && publications == 1
              && error != nil && committed == entries && Array(committed.suffix(3)) == tail)
        rejectSecond = false
        GameProfile.rejectPath = nil
        let changed = GameProfile(windowsPath: "L")
        changed.text = "personal = 1"
        try reopen()
        let recovered = try disk()
        check("recover only pending recommendations", recovered == entries && recovered.contains(earlier)
              && recovered.suffix(3).map { $0.fastSync } == [true, nil, true]
              && changed.text == "personal = 1\\n" && GameProfile(windowsPath: "M").text == rule.fileText)
        var chosen = tail[0]
        chosen.fastSync = false
        chosen.fpsMode = 2
        save(chosen)
        writes = 0
        try reopen()
        check("later edit survives", entries.contains(chosen) && writes == 0)

        // Save another game, edit only A, append another batch, or retry a failed recovery.
        for action in ["other", "edit", "append", "retry"] {
            let batch = ["A", "B", "C"].map { LibraryEntry(title: $0, relativePath: action + $0) }
            writes = 0; error = nil; rejectSecond = true
            let registered = scan(batch)
            let deferred = registered == 3 && writes == 2 && error != nil
            rejectSecond = false
            if action == "retry" {
                fail = true; error = nil
                try reopen()
                fail = false
                check("recovery write refused", error != nil && Array(entries.suffix(3)) == batch)
            }
            if action == "edit" {
                var player = batch[0]
                player.fpsMode = 2
                save(player)
            } else if action == "append" {
                _ = scan([LibraryEntry(title: "E", relativePath: action + "E")])
            } else {
                earlier.title = action
                save(earlier)
            }
            try reopen()
            let restored = try disk()
            let group = restored.filter { $0.relativePath.hasPrefix(action) }
            let modes = action == "edit" ? [2, 3, 3] : action == "append" ? [3, 3, 3, 3] : [3, 3, 3]
            check("pending after " + action, deferred && restored == entries && group.map { $0.fpsMode } == modes)
        }

        // The failed second write can outlive a temporarily unavailable profile or rule.
        for action in ["partial", "missing", "rules"] {
            let batch = ["A", "B", "C"].map { LibraryEntry(title: $0, relativePath: action + $0) }
            writes = 0; error = nil; rejectSecond = true
            let added = scan(batch)
            let deferred = added == 3 && writes == 2 && error != nil
            rejectSecond = false
            let fm = FileManager.default
            let count = action == "partial" ? 1 : action == "missing" ? 3 : 0
            let paths = batch.prefix(count).compactMap { GameProfile(windowsPath: $0.windowsPath).url }
            for path in paths {
                try fm.moveItem(at: path, to: path.appendingPathExtension("held"))
                if action == "partial" { try fm.createDirectory(at: path, withIntermediateDirectories: false) }
            }
            if action == "rules" { GameRecommendations.rule = nil }
            writes = 0; error = nil
            try reopen()
            let modes = action == "partial" ? [1, 3, 3] : [1, 1, 1]
            check("defer " + action, deferred && error == nil && writes == (action == "partial" ? 1 : 0)
                  && entries.suffix(3).map { $0.fpsMode } == modes)
            if action != "partial" { save(earlier) }
            GameRecommendations.rule = rule
            for path in paths {
                if action == "partial" { try fm.removeItem(at: path) }
                try fm.moveItem(at: path.appendingPathExtension("held"), to: path)
            }
            try reopen()
            let restored = try disk()
            check("resume " + action, restored == entries && restored.suffix(3).allSatisfy { $0.fpsMode == 3 })
            writes = 0
            try reopen()
            check("settled " + action, writes == 0)
        }

        // A stale mark cannot authorize new fields when the profile write fails.
        // With the same version, a sibling still commits its own successful update.
        for action in ["version", "content"] {
            entries = []
            let paths = action == "version" ? ["versionA"] : ["contentA", "contentB"]
            let batch = paths.map { LibraryEntry(title: $0, relativePath: $0) }
            GameRecommendations.rule = rule
            writes = 0; error = nil; rejectSecond = true
            let deferred = scan(batch) == batch.count && writes == 2 && error != nil
            rejectSecond = false
            let replacement = GameRecommendation(id: rule.id, title: rule.title, version: action == "version" ? 2 : 1,
                                                 config: "mode = 2", fpsMode: 2, resolution: "1920x1080")
            GameRecommendations.rule = replacement
            GameProfile.rejectPath = paths[0]
            writes = 0; error = nil
            GameRecommendations.lookups = 0
            try reopen()
            let partial = try disk()
            let modes = action == "version" ? [1] : [1, 2]
            check("one lookup per pending " + action, GameRecommendations.lookups == paths.count)
            check("defer changed " + action, deferred && error == nil && partial == entries
                  && partial.first == batch.first && GameProfile(windowsPath: paths[0]).text == rule.fileText
                  && writes == paths.count - 1 && partial.map { $0.fpsMode } == modes)
            GameProfile.rejectPath = nil
            writes = 0
            try reopen()
            let restored = try disk()
            check("resume changed " + action, writes == 1 && restored == entries && restored.count == paths.count
                  && restored.allSatisfy { $0.fpsMode == 2 && $0.resolution == replacement.resolution
                      && GameProfile(windowsPath: $0.windowsPath).text == replacement.fileText })
        }

        // A text-only rule must not turn a normal update into a first-time setup.
        let plain = GameRecommendation(id: "plain", title: "Text", version: 1, config: "mode = 1")
        let update = GameRecommendation(id: "plain", title: "Text", version: 2, config: "mode = 2",
                                        avx: true, fastSync: true, fpsMode: 3, resolution: "1600x900")
        for action in ["plain", "live", "update", "readOnly", "equal", "manual"] {
            entries = []
            let item = LibraryEntry(title: action, relativePath: action)
            let profile = GameProfile(windowsPath: action)
            var first = plain
            if action == "equal" { first.fpsMode = 1 }
            if action == "manual" { first = update; profile.text = first.fileText }
            GameRecommendations.rule = first
            writes = 0; error = nil
            let accepted = scan([item]) == 1 && writes == 1
            let updating = action == "live" || action == "update"
            if updating { GameRecommendations.rule = update }
            if action == "live" { applyRecommendations() }
            fail = action == "readOnly"
            writes = 0
            try reopen()
            fail = false
            check(action + " preserves fields", accepted && entries == [item] && writes == 0 && error == nil
                  && !LibraryPrefs.avx(action) && profile.text == (updating ? update.fileText : first.fileText))
        }

        // A fixed size equal to the default still disables future panel matching.
        entries = []
        var fixed = plain
        fixed.resolution = "1280x720"
        GameRecommendations.rule = fixed
        writes = 0; rejectSecond = true
        _ = scan([LibraryEntry(title: "Fixed", relativePath: "fixed")])
        rejectSecond = false
        try reopen()
        let fixedRows = try disk()
        check("fixed size recovery", fixedRows == entries && fixedRows.count == 1
              && fixedRows.first?.resolution == fixed.resolution && fixedRows.first?.iDeckAutomaticResolution == nil)

        // A companion appearing during registration changes the standard match.
        // Its switches must follow the same rule as the saved recovery IDs.
        entries = []
        let standard = GameRecommendation(id: GameRecommendations.standardID, title: "Default", version: 1, config: "base = 1")
        let rows = ["Switch.exe", "personal"].map { LibraryEntry(title: $0, relativePath: $0) }
        let profile = GameProfile(windowsPath: "Switch.exe")
        let personal = GameProfile(windowsPath: "personal")
        let companion = url.appendingPathExtension("companion")
        GameRecommendations.rule = standard
        GameRecommendations.active.rules = [
            .init(recommendation: rule, match: .init(programs: [.init(name: "switch.exe", beside: "companion")])),
            .init(recommendation: standard, match: nil)
        ]
        GameRecommendations.lookups = 0
        writes = 0; error = nil; rejectSecond = true
        beforeFirstWrite = {
            try! Data().write(to: companion)
            personal.text = "player = keep"
        }
        let count = scan(rows)
        beforeFirstWrite = nil
        rejectSecond = false
        let initial = try disk()
        check("companion after projection", count == 2 && writes == 2 && error != nil && initial == rows
              && profile.text == rule.fileText && LibraryPrefs.avx("Switch.exe"))
        check("one lookup per companion", GameRecommendations.lookups == rows.count)
        check("late manual profile", personal.text == "player = keep\\n" && !LibraryPrefs.avx("personal"))
        writes = 0
        try reopen()
        let upgraded = try disk()
        check("recover companion fields", writes == 1 && upgraded == entries && upgraded.first?.fpsMode == 3
              && upgraded.last == rows.last && profile.text == rule.fileText && LibraryPrefs.avx("Switch.exe")
              && personal.text == "player = keep\\n")

        // A file-dependent rule with projected switches can disappear too.
        entries = []
        let reverse = LibraryEntry(title: "Reverse", relativePath: "Switch.exe")
        profile.text = ""
        prefs.values = [:]
        writes = 0
        beforeFirstWrite = { try! FileManager.default.removeItem(at: companion) }
        let reversed = scan([reverse])
        beforeFirstWrite = nil
        try reopen()
        check("companion removed", reversed == 1 && entries == [reverse] && profile.text == standard.fileText
              && !LibraryPrefs.avx("Switch.exe"))

        // A negative condition can hide a same-name fallback with switches.
        // If all choices are text-only, there is no need to rewrite the library.
        let textOnly = GameRecommendationList.Rule(recommendation: plain, match: .init(programs: [
            .init(name: "other.exe", notBeside: "companion")
        ]))
        GameRecommendations.active.rules = [textOnly, .init(recommendation: standard, match: nil)]
        let other = LibraryEntry(title: "Other", relativePath: "Other.exe")
        entries = []
        writes = 0
        let textCount = scan([other])
        try reopen()
        check("text-only companion", textCount == 1 && writes == 1 && entries == [other])
        GameRecommendations.active.rules.append(.init(recommendation: rule, match: .init(programs: [
            .init(name: "other.exe")
        ])))
        entries = []
        prefs.values = [:]
        GameProfile(windowsPath: other.windowsPath).text = ""
        writes = 0; rejectSecond = true
        beforeFirstWrite = { try! Data().write(to: companion) }
        let fallbackCount = scan([other])
        beforeFirstWrite = nil
        rejectSecond = false
        try reopen()
        check("recover unconditional fallback", fallbackCount == 1 && entries.first?.fpsMode == 3
              && GameProfile(windowsPath: other.windowsPath).text == rule.fileText)

        // A folder can match before an App ID. Editing that rule must change the next match.
        var steam = GameRecommendationList.empty
        steam.rules = [
            .init(recommendation: plain, match: .init(steamFolders: ["sample"])),
            .init(recommendation: rule, match: .init(steamAppIDs: [42]))
        ]
        func steamMatch() -> GameRecommendation? {
            steam.match(windowsPath: "C:/steamapps/common/Sample", steamAppID: 42, fileExists: { _ in false })
        }
        check("Steam folder before App ID", steamMatch() == plain)
        steam.rules[0].match?.steamFolders = []
        check("Steam rule edit", steamMatch() == rule)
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
