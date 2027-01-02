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
@MainActor fileprivate final class UserDefaults {
    static let standard = UserDefaults()
    var values = [String: Any]()
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
}
enum DisplayMode: String { case fit, fill, stretch }
enum ResolutionChoices { static let screen720Value: String? = nil }
enum BCDStartPlan {
""" + span("BCDGameStart", "    static let swapKey =", "    static let maxRules") + """
}
@MainActor struct GameProfile {
    static var reject = false
    static var rejectPath: String?
    let windowsPath: String
    var url: URL? { URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathExtension(windowsPath) }
""" + span("GameProfiles", "    var text: String {", "    /// key -> value")
recommendations += span("GameProfiles", "    static func parse(_ text:", "    /// True when the file sets") + "}\n"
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
    static let standard: GameRecommendation? = nil
    static func driveFileExists(_ path: String) -> Bool {
        let file = path.split(separator: "\\\\").last!
        return FileManager.default.fileExists(atPath: CommandLine.arguments[1] + "." + file)
    }
    static func drivePrograms(_ path: String) -> [String] { [] }
    static func match(windowsPath: String, steamAppID: Int?, fileExists: (String) -> Bool,
                      programsIn: ((String) -> [String])?) -> GameRecommendation? {
        lookups += 1
        return active.match(windowsPath: windowsPath, steamAppID: steamAppID,
                            fileExists: fileExists, programsIn: programsIn) ?? rule
    }
    nonisolated """ + matcher[matcher.index("static func steamCommonFolder("):]
recommendations += span(policy, "extension GameRecommendations {", "    /// A madeira-bcd home screen game")
recommendations += span(policy, "    static func followsList(", "    /// The question before a reset.")
recommendations += span(policy, "    private static func due(", "    private static func clear(")
recommendations += span(policy, "    private static func clear(", "    /// The switches a library entry")
recommendations += span(policy, "    static func reset(_ entry:", "    /// The line under Reset to Recommended")
recommendations += span(policy, "    private static func takeEntryFields(", "    /// Whether a C:") + "}\n"

# Exercise the actual confirmation handlers and live backend, including their status and draft.
page = span("BCDGamePage", "    private func run(_ action: BCDGameAction", "        case .syncCloud:")
reset = span("BCDGamePage", "struct BCDGameError:", "\n}") + "\n}\n"
reset += span("BCDGamePage", "enum BCDRecommendedRefresh:", "\n}") + "\n}\n" + """
// A successful list fetch. The comparison, offer and page status use the live methods.
@MainActor struct RecommendationsSource {
    enum Origin { case builtIn }
    enum Update { case upToDate, updated, rejected, offline(Int, Origin, Bool) }
    static let shared = RecommendationsSource()
    func refresh() async -> Update { .upToDate }
}
struct BCDGame { let id: UUID }
enum ResetAction { case resetToRecommended, applyRecommended(changes: Int) }
@MainActor final class ResetPage {
    var configDraft: String? = "draft"
    var messages = [String: String]()
    var backend: ResetPage? { self }
    var game: BCDGame?
    var busy = Set<String>()
    var offered: Int?
    func reload() {}
    func request(_ action: ResetAction) {
        if case .applyRecommended(let changes) = action { offered = changes }
    }
    func fetch(_ target: BCDGame) async {
        game = target
        offered = nil
        refreshRecommended()
        while busy.contains("recommended") { await Task.yield() }
    }
    func entry(for game: BCDGame) -> LibraryEntry? { LibraryModel.shared.entries.first { $0.id == game.id } }
"""
reset += span("BCDGamePageLive", "    private func change(", "    /// A line of the game's own file")
reset += span("BCDGamePageLive", "    func resetToRecommended(", "    func setTuning(")
reset += span("BCDGamePage", "    func refreshRecommended()", "    /// Report a problem:") + """
    func run(_ action: ResetAction, _ game: BCDGame) {
        switch action {
""" + page[page.index("        case .resetToRecommended:"):] + """
        }
    }
}
"""

# Start at the main-queue callback with synthetic inspection results, before or after batching.
queue = importer.index("DispatchQueue.main.async", importer.index("enum BCDLibraryImport {"))
finish = importer[importer.index("\n", queue):importer.index("\n            }", queue)]
save = library[library.index("    func save(_ entry: LibraryEntry)"):library.index("    func remove(_ id: UUID)")]
if "func saveScannedGames(" in library:
    save += extract("func saveScannedGames(")
save += extract("func remove(_ id: UUID)")
persist = extract("@discardableResult\n    private func persist(")
pending = load_pending = ""
if "private var pendingScanIDs" in library:
    if "private var pendingScanIDs" not in save:
        pending = extract("private var pendingScanIDs", "\n") + extract("private func sameScanFields(")
    load_pending = extract("            pendingScanIDs = Set(doc.", "\n")
# Keep the menu's FPS action, close, save and recommendation code together.
# Only the display driver, overlay, controller and other session services are inert.
session = span("BCDSessionLive", "    private func closeMenuModel(save:", "    func openMenu()")
session += """
    func choose(_ row: String, _ value: String) {
        switch row {
""" + span("BCDSessionLive", '        case "fps":', '        case "pad.mode":') + """
        default: fatalError(row)
        }
    }
    func close() { hud.menu = 1; closeMenuModel(save: true) }
    var model: LibraryModel { self }
    var current: UUID?, menuSource: Menu?, hud = Menu(), desktopHome = false, deckTool: Int?
    var savedControls = [Control](), savedLayout: String?, deckBar = Menu()
    var fpsMode = 1, sessionMessage = "", performance = false, overlayFields = [String]()
    enum MetalBackedView { static func refreshDisplayMode(reason: String) {} }
""" + span("Library", "    @Published var displayMode =", "    @Published var error:").replace("@Published ", "") + """
    func startMenu(_ entry: LibraryEntry) {
        current = entry.id
        displayMode = entry.displayMode
""" + span("Library", "        fpsMode = entry.fpsMode;", "        opacity = min(max(entry.controlOpacity") + """
    }
    var opacity = 1.0, controllerMode: String?, controllerBinds = [String: Int](), padMouseVertical = 1.0
""" + extract("func setFPS(_ mode:") + extract("func saveCurrentProfile()")
session += "".join(line + "\n" for line in library.splitlines() if line.startswith(("    private var savedMenu", "    func menuPicked")))
source = """
import Foundation
struct Menu { var menu: Int?, override: Bool?; func dispose() {} }
struct Control: Codable, Equatable { var face: Face?; struct Face: Codable, Equatable { var text: String? } }
struct TouchControlsModel {
    static let shared = Self()
    var controls = [Control](), layoutID: String?, visible = false, sizeScale = 1.0
    // Presets are disabled in this batch test, so nothing is refitted.
    var deckStoredControls: [Control] { controls }
    var deckStoredLayout: String? { layoutID }
}
@MainActor enum BCDDuoFeatures { static var active = false }
enum MadeiraConfig { static func flag(_ key: String) -> Bool { true } }
enum GamepadInput { static let keyboardMouseAvailable = false }
enum ControlPresetsModel { static let enabled = false }
struct BCDHUDState { static let shared = Self(); func save(into entry: inout LibraryEntry) {} }
struct LibraryController { static let shared = Self(); func configure(enabled: Bool, ownsInput: Bool) {} }
enum AutoTune { static let enabled = false }
enum BCDSessionRecorder { static func deckSettingChanged() {} }
struct ThermalPacing { static let shared = Self(); func userChose() {} }
enum ProMotionIntent { static func supportedMode(_ mode: Int) -> Int { mode }; static func apply(mode: Int) {} }
func madeira_set_vsync_locked(_ mode: Int) {}
struct LibraryEntry: Codable, Equatable {
    var controls: [Control]?, controlLayout: String?, touchControls = false, deckPlayBar: Bool?
    var lastPlayed: Date?, performance = false, overlayFields = [String](), controlOpacity = 1.0, controlSize = 1.0
    var controllerMode: String?, controllerBinds: [String: Int]?, padMouseVertical: Double?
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
""" + span("Library", "    var displayMode: DisplayMode {", "\n") + """
    var windowsPath: String { relativePath }
    var desktop: Bool?
    var config: String?
    var frameGeneration: Bool?
    var metalFXUpscale: Double?
    var fastSync: Bool?
    var semaphoreFastPath: Bool?
""" + span("Library", "    var display: String?", "    var fpsMode = 1") + """    var fpsMode = 1
    var resolution = "1280x720" { didSet { iDeckAutomaticResolution = nil } }
    var iDeckAutomaticResolution: String? = "1280x720"
}
struct LogStore {
    enum Level { case normal, error }
    static let shared = LogStore()
    func log(_ line: String, level: Level = .normal) {}
}
""" + recommendations + reset + """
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
""" + session + extract("private struct Document:", "\n") + pending + extract("private func applyRecommendations(") + save + persist + """
    func reopen() throws {
        let doc = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
""" + load_pending + """
        entries = doc.entries
        applyRecommendations()
    }
    func finish(_ found: [LibraryEntry], done: (Int?) -> Void) {
""" + finish + """
    }
    static func main() async throws { try await shared.check() }

    func check() async throws {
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

        // An edit can precede the first successful profile write, even across restarts.
        for key in ["released", "held", "fpsOnly", "fixedDefault"] {
            entries = []
            let row = LibraryEntry(title: key, relativePath: key)
            GameRecommendations.rule = rule
            GameProfile.rejectPath = key
            let added = scan([row])
            let initial = try disk()
            var edited = row
            if key != "fixedDefault" { edited.fpsMode = 4 }
            if key != "fpsOnly" { edited.resolution = key == "fixedDefault" ? row.resolution : "1920x1080" }
            if key != "held" { GameProfile.rejectPath = nil }
            save(edited)
            let saved = try disk()
            GameProfile.rejectPath = nil
            try reopen()
            let recovered = try disk()
            try reopen()
            let again = try disk()
            let size = key == "fpsOnly" ? rule.resolution : edited.resolution
            check("first profile " + key, added == 1 && initial == [row] && saved == (key == "held" ? [edited] : recovered)
                  && recovered == again && again == entries && again.first?.fpsMode == (key == "fixedDefault" ? 3 : 4)
                  && again.first?.resolution == size && again.first?.iDeckAutomaticResolution == nil
                  && again.first?.fastSync == true && LibraryPrefs.avx(key) && GameProfile(windowsPath: key).text == rule.fileText)
        }

        // Run the details page's FPS action, including its distinction between 60 and the default.
        @MainActor func selectFPS(_ value: String) {
            let game = entries[0]
            @MainActor func change(_ game: LibraryEntry, _ edit: (inout LibraryEntry) -> Void) {
                var item = game
                edit(&item)
                save(item)
            }
""" + span("BCDGamePageLive", '        case "fps":', '        case "orientation":').split("\n", 1)[1] + """
        }
        func hasFPSChoice() throws -> Bool {
            String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("iDeckFPS60Choice")
        }
        for action in ["save", "restart", "delay", "automatic", "noRule"] {
            entries = []
            let key = "fps-" + action
            GameRecommendations.rule = action == "noRule" ? nil : rule
            GameProfile.rejectPath = key
            writes = 0
            let added = scan([LibraryEntry(title: key, relativePath: key)])
            selectFPS("4")
            if action == "save" { GameProfile.rejectPath = nil }
            if action == "automatic" {
                var item = entries[0]
                item.fpsMode = 1
                save(item)
            } else { selectFPS("1") }
            let retry = try hasFPSChoice()
            if action == "delay" {
                try reopen()
                GameRecommendations.rule = nil
                selectFPS("1")
            }
            GameRecommendations.rule = rule
            GameProfile.rejectPath = nil
            try reopen()
            try reopen()
            let result = try disk()
            let pending = try hasFPSChoice()
            let manual = action != "automatic" && action != "noRule"
            check(key, added == 1 && retry == (manual && action != "save") && !pending
                  && writes == (action == "save" ? 3 : action == "delay" ? 5 : 4)
                  && result == entries && result.first?.fpsMode == (manual ? 1 : 3)
                  && result.first?.fastSync == true && GameProfile(windowsPath: key).text == rule.fileText)
        }

        // A non-nil switch is explicit even when it equals the default. The other still follows the rule.
        for held in [false, true] {
            for value in [false, true] {
                entries = []
                let key = "held-\\(held)-value-\\(value)"
                var rows = ["sync", "semaphore"].map { LibraryEntry(title: $0, relativePath: key + $0) }
                var recommendation = rule
                recommendation.fastSync = !value
                recommendation.semaphoreFastPath = !value
                GameRecommendations.rule = recommendation
                GameProfile.reject = true
                let added = scan(rows)
                rows[0].fastSync = value
                rows[1].semaphoreFastPath = value
                GameProfile.reject = held
                save(rows[0])
                save(rows[1])
                let saved = try disk()
                GameProfile.reject = false
                try reopen()
                let restored = try disk()
                check("switches " + key, added == 2 && saved == (held ? rows : restored) && restored == entries
                      && restored.map { $0.fastSync } == [value, !value]
                      && restored.map { $0.semaphoreFastPath } == [!value, value]
                      && restored.allSatisfy { LibraryPrefs.avx($0.windowsPath)
                          && GameProfile(windowsPath: $0.windowsPath).text == rule.fileText })
            }
        }

        // A selected "fit" is explicit. Only the untouched row takes the rule's scaling.
        for held in [false, true] {
            for (mode, choice) in [("fit", "fill"), ("stretch", "fit")] {
                entries = []
                let key = "scale-\\(mode)-\\(held)"
                var rows = ["selected", "untouched"].map { LibraryEntry(title: $0, relativePath: key + $0) }
                var recommendation = rule
                recommendation.display = mode
                GameRecommendations.rule = recommendation
                GameProfile.reject = true
                let added = scan(rows)
                rows[0].display = choice
                GameProfile.reject = held
                save(rows[0])
                let saved = try disk()
                GameProfile.reject = false
                try reopen()
                let restored = try disk()
                let expected: [String?] = [choice, mode == "fit" ? nil : mode]
                check(key, added == 2 && saved.first?.display == choice && restored == entries
                      && restored.map { $0.display } == expected && restored.allSatisfy { $0.fpsMode == 3 })
            }
        }

        // Re-adding a path can reuse a rule only if both the stamp and its file still match.
        let prior = GameRecommendation(id: "return", title: "Sample", version: 1,
                                       config: "label = Café", fpsMode: 2, resolution: "1400x800")
        let equivalent = "label = Cafe\\u{301}"
        for key in ["denied", "manualOld", "sameEdited", "gone", "unicode", "upgraded", "unchanged"] {
            entries = []
            let row = LibraryEntry(title: key, relativePath: key)
            let profile = GameProfile(windowsPath: key)
            GameRecommendations.rule = prior
            let added = scan([row])
            remove(row.id)
            if key == "manualOld" { profile.text = "personal = 1" }
            if key == "sameEdited" { profile.text = equivalent }
            if key == "gone" { profile.text = "" }
            let before = profile.text
            let updated = GameRecommendation(id: prior.id, title: prior.title, version: 2,
                                             config: key == "unicode" ? equivalent : "mode = 2",
                                             fpsMode: 3, resolution: "1600x900")
            if key != "unchanged" && key != "sameEdited" { GameRecommendations.rule = updated }
            if key == "denied" || key == "gone" || key == "unicode" { GameProfile.rejectPath = key }
            let count = scan([row])
            let saved = try disk()
            try reopen()
            GameProfile.rejectPath = nil
            let held = try disk()
            let mode = key == "upgraded" ? 3 : key == "unchanged" ? 2 : 1
            let size = mode == 3 ? updated.resolution : mode == 2 ? prior.resolution : row.resolution
            let expected = key == "upgraded" ? updated.fileText : before
            check("readd " + key, added == 1 && count == 1 && saved == held && held == entries
                  && held.first?.fpsMode == mode && held.first?.resolution == size
                  && (key != "gone" || before.isEmpty) && profile.text.utf8.elementsEqual(expected.utf8))
        }

        for action in [ResetAction.resetToRecommended, .applyRecommended(changes: 2)] {
            let key = "reset-" + String(describing: action)
            let page = ResetPage()
            let row = LibraryEntry(title: key, relativePath: key, config: "mine",
                                   frameGeneration: true, metalFXUpscale: 1.5, fpsMode: 4)
            let game = BCDGame(id: row.id), profile = GameProfile(windowsPath: key)
            GameRecommendations.rule = rule
            profile.text = "personal = 1"
            entries = []
            save(row)
            let prior = try Data(contentsOf: url)
            let oldMark = prefs.dictionary(forKey: "madeira.recommended.applied") as? [String: String]
            GameProfile.rejectPath = key
            writes = 0
            page.run(action, game)
            let held = try Data(contentsOf: url)
            let mark = prefs.dictionary(forKey: "madeira.recommended.applied") as? [String: String]
            check(key + " refused", writes == 0 && entries == [row] && held == prior && mark == oldMark
                  && !LibraryPrefs.avx(key) && profile.text == "personal = 1\\n"
                  && page.configDraft == "draft" && page.messages["recommended"] == "Not saved")
            GameProfile.rejectPath = nil
            error = nil
            page.messages.removeAll()
            fail = true
            page.run(action, game)
            fail = false
            let unchanged = try disk()
            let retry = page.messages["recommended"] ?? ""
            check(key + " library refused", unchanged == [row] && entries == unchanged && profile.text == rule.fileText
                  && retry.contains("Reset to Recommended") && error?.hasPrefix(retry + "\\n") == true
                  && page.configDraft == "draft")
            error = nil
            writes = 0
            await page.fetch(game)
            check(key + " refresh keeps reset guidance", page.messages["recommended"] == retry && page.offered == nil
                  && page.messages["recommendedCheck"] == "The recommendation list is up to date."
                  && entries == [row] && writes == 0)
            try reopen()
            let next = ResetPage()
            await next.fetch(game)
            check(key + " matching text alone", next.messages["recommended"] == nil && next.offered == nil
                  && next.messages["recommendedCheck"] == page.messages["recommendedCheck"] && entries == [row])
            profile.text = "my = edit"
            LibraryPrefs.setAVX(false, for: key)
            await next.fetch(game)
            check(key + " preserves later edits", (next.offered ?? 0) > 0 && !LibraryPrefs.avx(key)
                  && profile.text == "my = edit\\n" && entries == [row] && writes == 0)
            page.run(action, game)
            let restored = try disk()
            check(key + " retry", writes == 1 && restored == entries && restored.first?.fpsMode == 3
                  && restored.first?.frameGeneration == nil && restored.first?.metalFXUpscale == nil
                  && restored.first?.config == nil && LibraryPrefs.avx(key) && profile.text == rule.fileText
                  && page.configDraft == nil && page.messages["recommendedCheck"] == nil
                  && page.messages["recommended"] != nil && page.messages["recommended"] != retry
                  && page.messages["recommended"] != "Not saved")
        }

        // A reset by path must also stop on profile refusal. Omitted switches stay untouched.
        let kept = LibraryEntry(title: "Kept", relativePath: "kept", config: "mine", fpsMode: 4)
        let target = GameProfile(windowsPath: kept.windowsPath)
        target.text = "my = lines"
        entries = []
        save(kept)
        GameRecommendations.rule = GameRecommendation(id: "text", title: "Text", version: 1, config: "x = 1")
        GameProfile.rejectPath = kept.windowsPath
        writes = 0
        let refused = GameRecommendations.reset(windowsPath: kept.windowsPath, title: kept.title)
        check("path reset refused", refused == nil && writes == 0 && entries == [kept])
        GameProfile.rejectPath = nil
        let partial = GameRecommendations.reset(windowsPath: kept.windowsPath, title: kept.title)
        check("path reset partial", partial?.id == "text" && entries.first?.config == nil
              && entries.first?.fpsMode == 4 && target.text == partial?.fileText)

        // An empty list clears the config only. A missing profile already satisfies the request.
        GameRecommendations.rule = nil
        save(kept)
        let resetPage = ResetPage()
        resetPage.run(.resetToRecommended, BCDGame(id: kept.id))
        check("reset without rule", resetPage.configDraft == nil && entries.first?.config == nil
              && entries.first?.fpsMode == 4 && target.text.isEmpty)
        save(kept)
        resetPage.configDraft = "draft"
        resetPage.run(.resetToRecommended, BCDGame(id: kept.id))
        check("reset absent profile", resetPage.configDraft == nil && entries.first?.config == nil
              && entries.first?.fpsMode == 4 && target.text.isEmpty)

        // A directory in place of a profile cannot be mistaken for an absent file.
        save(kept)
        let configURL = target.url!
        try FileManager.default.createDirectory(at: configURL, withIntermediateDirectories: false)
        resetPage.configDraft = "draft"
        writes = 0
        resetPage.run(.resetToRecommended, BCDGame(id: kept.id))
        check("reset cannot clear", writes == 0 && entries == [kept] && resetPage.configDraft == "draft"
              && resetPage.messages["recommended"] == "Not saved" && FileManager.default.fileExists(atPath: configURL.path))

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

        // A specific rule replaces the standard profile and fills untouched fields.
        // Values from a previous rule alone do not prove that the player edited them.
        for pending in [false, true] {
            for edit in ["none", "fps", "size", "display", "fast", "semaphore", "back60", "all",
                         "inherited", "editAgain", "defaultFit", "backFit", "text"] {
                entries = []
                prefs.values = [:]
                profile.text = ""
                var first = standard
                if edit == "inherited" {
                    first.fastSync = false
                    first.semaphoreFastPath = false
                    first.fpsMode = 4
                    first.resolution = "1920x1080"
                    first.display = "fill"
                }
                var next = rule
                let changeScale = edit == "defaultFit" || edit == "backFit"
                next.display = changeScale ? "stretch" : "fit"
                GameRecommendations.rule = first
                GameRecommendations.active.rules[0].recommendation = next
                GameRecommendations.active.rules[1].recommendation = first
                let item = LibraryEntry(title: edit, relativePath: "Switch.exe")
                let accepted = scan([item]) == 1 && profile.text == first.fileText
                var row = entries[0]
                let initial = edit != "inherited" || (row.fpsMode == 4 && row.resolution == "1920x1080"
                    && row.display == "fill" && row.fastSync == false && row.semaphoreFastPath == false)
                let all = edit == "all"
                if all || edit == "fps" || edit == "editAgain" { row.fpsMode = 4 }
                if all || edit == "size" { row.resolution = item.resolution }
                if all || edit == "display" || edit == "backFit" { row.display = "fill" }
                if edit == "defaultFit" { row.display = "fit" }
                if all || edit == "fast" { row.fastSync = false }
                if all || edit == "semaphore" { row.semaphoreFastPath = false }
                save(row)
                if edit == "editAgain" { selectFPS("2") }
                if edit == "backFit" { row.display = "fit"; save(row) }
                if edit == "back60" { selectFPS("4"); selectFPS("1") }
                if edit == "text" { profile.text = "manual = 1" }
                if pending {
                    try JSONEncoder().encode(Document(version: 1, entries: entries, pendingScanIDs: [item.id])).write(to: url)
                }
                let chosen = entries[0]
                try Data().write(to: companion)
                GameProfile.reject = true
                try reopen()
                GameProfile.reject = false
                var held = entries == [chosen]
                if pending {
                    // Advance the profile but refuse the library. Recovery must also
                    // protect the choices when the new stamp already matches.
                    fail = true
                    try reopen()
                    fail = false
                    let unchanged = try disk()
                    held = held && unchanged == [chosen]
                }
                try reopen()
                try reopen()
                let saved = try disk()
                var expected = item
                expected.fpsMode = all || ["fps", "back60", "editAgain"].contains(edit) ? chosen.fpsMode : 3
                expected.resolution = all || edit == "size" ? item.resolution : next.resolution!
                expected.display = changeScale ? (edit == "backFit" ? "fit" : "stretch")
                                              : (all || edit == "display" ? "fill" : nil)
                expected.fastSync = !(all || edit == "fast")
                expected.semaphoreFastPath = !(all || edit == "semaphore")
                if edit == "text" { expected = chosen }
                let text = edit == "text" ? "manual = 1\\n" : next.fileText
                check("standard upgrade \\(edit) pending=\\(pending)", accepted && initial && held
                      && profile.text == text && saved == [expected] && entries == saved)
                try FileManager.default.removeItem(at: companion)
            }
        }
        GameRecommendations.rule = standard

        // Session settings must survive both the ordinary reopen and a pending scan recovery.
        for duo in [false, true] {
            BCDDuoFeatures.active = duo
            for pending in [false, true] {
                for edit in ["none", "default60", "fps", "fill", "both", "back60", "backFit", "backBoth",
                             "refused", "readOnly", "failed40", "readOnly40", "failedBoth", "modelOnly"] {
                    entries = []
                    prefs.values = [:]
                    profile.text = ""
                    var next = rule
                    next.display = "stretch"
                    GameRecommendations.active.rules[0].recommendation = next
                    var item = LibraryEntry(title: edit, relativePath: "Switch.exe")
                    let backFit = edit == "backFit" || edit == "backBoth"
                    let fill = edit == "fill" || edit == "both"
                    if backFit { item.display = "fill" }
                    let accepted = scan([item]) == 1 && profile.text == standard.fileText
                    current = item.id
                    fpsMode = item.fpsMode
                    displayMode = backFit ? .fill : .fit
                    close()
                    if ["back60", "backBoth", "refused", "readOnly"].contains(edit) { choose("fps", "4") }
                    if ["failed40", "readOnly40", "failedBoth"].contains(edit) {
                        let original = try Data(contentsOf: url)
                        readOnly = edit == "readOnly40"
                        fail = !readOnly
                        writes = 0; publications = 0; error = nil
                        choose("fps", "4")
                        let denied = try Data(contentsOf: url)
                        check("first cap refused \(edit) duo=\(duo) pending=\(pending)", fpsMode == 4
                              && entries.first?.fpsMode == 1 && denied == original && error != nil
                              && writes == (readOnly ? 0 : 1) && publications == 0)
                    }
                    // A model value alone does not prove a previous choice in this session.
                    if edit == "modelOnly" { fpsMode = 4 }
                    let before = try Data(contentsOf: url)
                    fail = edit == "refused" || edit == "failedBoth"
                    readOnly = edit == "readOnly"
                    writes = 0; publications = 0; error = nil
                    if fill { choose("scale", "fill") }
                    if backFit { choose("scale", "fit") }
                    if edit == "both" { choose("fps", "4") }
                    else if edit == "fps" { choose("fps", "0") }
                    else if !["none", "fill", "backFit"].contains(edit) { choose("fps", "1") }
                    var held = edit != "default60" || (writes == (duo ? 1 : 0) && publications == writes)
                    if fail || readOnly {
                        let data = try Data(contentsOf: url)
                        held = data == before && error != nil && writes == (fail ? 1 : 0) && publications == 0
                        fail = false; readOnly = false; error = nil
                    }
                    close()
                    let chosen = try disk()
                    let transient = try hasFPSChoice()
                    writes = 0; publications = 0
                    close(); close()
                    let stable = writes == (duo ? 2 : 0) && publications == writes && entries == chosen
                    if pending {
                        try JSONEncoder().encode(Document(version: 1, entries: entries, pendingScanIDs: [item.id])).write(to: url)
                    }
                    try Data().write(to: companion)
                    try reopen()
                    try reopen()
                    let saved = try disk()
                    let fps = ["both": 4, "fps": 0, "none": 3, "default60": 3, "backFit": 3, "fill": 3,
                               "modelOnly": 3][edit] ?? 1
                    let scale = fill ? "fill" : (backFit ? "fit" : "stretch")
                    check("menu upgrade \(edit) duo=\(duo) pending=\(pending)", accepted && held && stable
                          && !transient && chosen.first?.fpsMode == fpsMode && chosen.first?.display == displayMode.rawValue
                          && profile.text == next.fileText && saved == entries && saved.first?.fpsMode == fps
                          && saved.first?.display == scale && saved.first?.fastSync == true
                          && saved.first?.resolution == next.resolution && saved.first?.semaphoreFastPath == true
                          && saved.first?.iDeckStandardEdits == nil)
                    try FileManager.default.removeItem(at: companion)
                }
            }
        }
        BCDDuoFeatures.active = false

        // The running session still shows its launch settings when a companion
        // makes a new recommendation applicable. The next save can be game exit.
        for duo in [false, true] {
            BCDDuoFeatures.active = duo
            for edit in ["none", "fps", "scale", "again", "back", "refused", "launch", "launchRetry",
                         "sameFPS", "sameScale", "scaleBack", "both", "reverse", "model"] {
                entries = []
                prefs.values = [:]
                profile.text = ""
                let item = LibraryEntry(title: edit, relativePath: "Switch.exe")
                var accepted = scan([item]) == 1
                var launching = item
                if edit == "launchRetry" {
                    try Data().write(to: companion)
                    fail = true; error = nil; publications = 0
                    GameRecommendations.prepare(&launching)
                    save(launching)
                    let denied = try disk()
                    accepted = accepted && error != nil && denied == [item] && entries == denied && publications == 0
                    fail = false; error = nil
                }
                startMenu(launching)
                if edit == "launch" { try Data().write(to: companion); save(item) }
                close()
                if !edit.hasPrefix("launch") { try Data().write(to: companion) }
                // FPS saves immediately. Scaling alone waits until close.
                let keptFPS = ["sameFPS", "both", "reverse"].contains(edit)
                let keptScale = ["sameScale", "scaleBack", "both", "reverse"].contains(edit)
                if edit == "model" { displayMode = .fill; displayMode = .fit; fpsMode = 4; fpsMode = 1 }
                if edit == "reverse" { choose("fps", "1") }
                if edit == "scale" || edit == "scaleBack" { choose("scale", "fill") }
                if keptScale { choose("scale", "fit") }
                if keptFPS && edit != "reverse" { choose("fps", "1") }
                if edit == "fps" { choose("fps", "4") }
                close()
                let first = try disk()
                let firstFPS = keptFPS ? 1 : (edit == "fps" ? 4 : 3)
                let firstScale = keptScale ? "fit" : (edit == "scale" ? "fill" : "stretch")
                accepted = accepted && first == entries && first.first?.fpsMode == firstFPS
                    && first.first?.display == firstScale
                if edit == "refused" {
                    fail = true; error = nil; writes = 0; publications = 0
                    choose("fps", "4")
                    let denied = try disk()
                    accepted = accepted && denied == first && error != nil && writes == 1 && publications == 0
                    fail = false; error = nil; close()
                }
                if edit == "back" { choose("scale", "fill"); choose("fps", "4") }
                let explicit = edit == "again" || edit == "back"
                if explicit { choose("scale", "fit"); choose("fps", "1") }
                writes = 0; publications = 0
                saveCurrentProfile()
                let saved = try disk()
                let stable = writes == (duo ? 1 : 0) && publications == writes && entries == saved
                try reopen()
                let fps = explicit ? 1 : (edit == "refused" ? 4 : firstFPS)
                let scale = explicit ? "fit" : firstScale
                check("live menu \(edit) duo=\(duo)", accepted && stable && entries == saved
                      && saved.first?.fpsMode == fps && saved.first?.display == scale
                      && saved.first?.fastSync == first.first?.fastSync
                      && saved.first?.iDeckStandardEdits == nil && profile.text == rule.fileText)
                try FileManager.default.removeItem(at: companion)
            }
        }
        BCDDuoFeatures.active = false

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

        // Use the production preset selection and file stamps, including a
        // previously applied v1 preset and one edited by the player.
        let hoi = GameRecommendation(id: "hearts-of-iron-iv", title: "Hearts of Iron IV", version: 1,
                                     config: "env.MADEIRA_EC_HOOK_TRACE = 0")
        let launch = "env.MADEIRA_SPAWN_SWAP = dowser.exe=hoi4.exe\\n"
        var row = LibraryEntry(title: hoi.title, relativePath: "hoi", steamAppID: 394360)
        let profileHOI = GameProfile(windowsPath: row.windowsPath)
        GameRecommendations.rule = nil
        GameRecommendations.active.rules = [
            .init(recommendation: hoi, match: .init(steamAppIDs: [394360], programs: [.init(name: "dowser.exe")]))
        ]
        GameRecommendations.prepare(&row, new: true)
        check("Steam HOI4 first install", profileHOI.text == hoi.fileText + launch)
        check("old HOI4 preset", GameRecommendations.reset(&row, to: hoi) && profileHOI.text == hoi.fileText)
        GameRecommendations.prepare(&row)
        GameRecommendations.prepare(&row)
        check("Steam HOI4 upgrades once", profileHOI.text == hoi.fileText + launch
              && GameRecommendations.followsList(windowsPath: row.windowsPath) == true
              && GameRecommendations.active.rules.first?.recommendation == hoi)
        for choice in ["env.MADEIRA_SPAWN_SWAP = dowser.exe=custom.exe\\n", ""] {
            profileHOI.text = choice
            GameRecommendations.prepare(&row)
            check("HOI4 keeps manual choice", profileHOI.text == choice)
            _ = GameRecommendations.reset(&row)
            check("HOI4 reset", profileHOI.text == hoi.fileText + launch)
        }
        for id: Int? in [nil, 281990] {
            check("other dowser programs stay unchanged",
                  GameRecommendations.recommendation(windowsPath: "dowser.exe", steamAppID: id) == hoi)
        }
        for otherRule in [GameRecommendation(id: hoi.id, title: hoi.title, version: 2, config: hoi.config),
                          GameRecommendation(id: hoi.id, title: hoi.title, version: 1, config: profileHOI.text),
                          GameRecommendation(id: "other", title: hoi.title, version: 1, config: hoi.config)] {
            GameRecommendations.active.rules[0].recommendation = otherRule
            check("independent catalog choice", GameRecommendations.recommendation(for: row) == otherRule)
        }
        if !passed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="deck-library-") as tmp:
    test, exe = Path(tmp) / "Batch.swift", Path(tmp) / "batch"
    test.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1",
                    "-whole-module-optimization", "-num-threads", "1", test,
                    Path(__file__).resolve().parents[2] / "Core/DeckLanguage.swift", "-o", exe], check=True)
    sys.exit(subprocess.run([exe, Path(tmp) / "library.json"], timeout=30).returncode)
