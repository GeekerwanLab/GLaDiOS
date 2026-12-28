# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run on macOS with Xcode: python3 -B Tests/Runtime/game_config_migration.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"


def span(unit, start, end):
    text = (app / (unit + ".swift")).read_text()
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]


# Keep the host's profile accessor, parser and migration. Isolate preferences and inject a refused write.
profile = span("GameProfiles", "    var text: String {", "    // MARK: The curated switches")
profile = profile.replace("nonmutating set {", "nonmutating set {\n            Self.writes += 1\n            if Self.reject { return }")
save_edit = ""
if "    func saveEditedConfig(" in (app / "Library.swift").read_text():
    save_edit = span("Library", "    func saveEditedConfig(", "\n    }") + "\n    }\n"
source = """
import Foundation
""" + span("BCDGamePage", "enum BCDConfigSource:", "private func deckText<") + """
struct LibraryEntry: Equatable {
    var id: String { title }
    var title: String
    var iDeckFPS60Choice: String?
    var windowsPath: String { title }
    var config: String?
    var avx: Bool?
    var reportNVIDIA: Bool?
    var frameGeneration: Bool?
    var metalFXUpscale: Double?
}
struct LogStore {
    static let shared = LogStore()
    enum Level { case normal, error }
    func log(_ line: String, level: Level = .normal) {}
}
@MainActor struct GameProfile {
    static var reject = false
    static var writes = 0, requests = 0
    let windowsPath: String
    var url: URL? {
        Self.requests += 1
        return URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(windowsPath)
    }
""" + profile + """
}
@MainActor final class UserDefaults {
    static let standard = UserDefaults()
    var values = [String: Any]()
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
}
@MainActor """ + span("LibraryPrefs", "enum LibraryPrefs {", "    static func screenLabel(")
source += span("LibraryPrefs", "    private static func dict<", "    /// FNV-1a") + """
}
typealias BCDGame = Int
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var entries: [LibraryEntry] = []
    var reject = false
    func save(_ entry: LibraryEntry) { fatalError("Unexpected automatic preparation") }
    func persist(_ next: [LibraryEntry]) -> Bool {
        guard !reject else { return false }
        entries = next
        return true
    }
""" + save_edit + """
}
struct GameRecommendation {
    let id = "sample"
    let version = 1
    let fileText = "sample = 1\\n"
    var avx: Bool?, nvidia: Bool?, wineVCRT: Bool?, fastSync: Bool?, resolution: String?
}
@MainActor enum GameRecommendations {
    enum Write: String { case reset, updated }
    static var rule: GameRecommendation?
    static func recommendation(for entry: LibraryEntry) -> GameRecommendation? { rule }
    static func takeEntryFields(_ rec: GameRecommendation, _ entry: inout LibraryEntry) {}
    static func stamp(_ rec: GameRecommendation) -> String { rec.id }
    static func setMark(_ mark: String?, _ path: String) {}
""" + span("GameRecommendationsApply", "    static func reset(_ entry:", "    /// The madeira-bcd home screen's Reset to Recommended") + \
    span("GameRecommendationsApply", "    private static func put(", "    /// The switches a library entry") + """
}
@main @MainActor struct Probe {
    func entry(for game: BCDGame) -> LibraryEntry? { LibraryModel.shared.entries.first }
""" + span("BCDGamePageLive", "    func setLine(", "    // MARK: What the page shows") + \
    span("BCDGamePageLive", "    func saveConfig(_ text:", "    func knownStoreGames(") + """
    static func main() throws { try Probe().run() }
""" + span("BCDGamePageLive", "    private func moveOldFields(", "    func set(_ setting:") + r"""
    func run() throws {
        var failed = false
        func check(_ name: String, _ ok: Bool) {
            print(ok ? "PASS" : "FAIL", name)
            if !ok { failed = true }
        }
        var fresh = LibraryEntry(title: "fresh")
        check("no legacy fields", !moveOldFields(&fresh) && GameProfile.requests == 0)

        let lines = "fps-limit = 40\n# 旧设置", existing = "fps-limit = 60\n# existing\n"
        let profile = GameProfile(windowsPath: "legacy")
        profile.text = existing
        var row = LibraryEntry(title: "legacy", config: lines, avx: true, reportNVIDIA: false,
                               frameGeneration: true, metalFXUpscale: 1.5)
        var saved = row
        saved.avx = nil
        GameProfile.reject = true
        check("only preference moved", moveOldFields(&row) && LibraryPrefs.avx(row.windowsPath)
              && row == saved && profile.text == existing)
        row = saved
        check("still refused", !moveOldFields(&row) && row == saved)
        row = saved
        GameProfile.reject = false
        GameProfile.writes = 0
        check("retry", moveOldFields(&row) && row.config == nil && row.frameGeneration == nil
              && row.metalFXUpscale == nil && profile.get("fps-limit") == "60"
              && profile.get("env.MADEIRA_FRAMEGEN") == "1" && profile.get("metalfx-upscale") == "1.5"
              && profile.text.utf8.starts(with: (lines + "\n" + existing).utf8) && GameProfile.writes == 1)

        // Discard the changed entry as a failed library save would. A subsequent edit must survive.
        row = saved
        let edited = profile.text + "metalfx-upscale = 2\n"
        profile.text = edited
        GameProfile.writes = 0
        check("retry after library failure", moveOldFields(&row) && row.config == nil && row.frameGeneration == nil
              && row.metalFXUpscale == 1.5 && GameProfile.writes == 0 && profile.text.utf8.elementsEqual(edited.utf8))

        for (name, config, other) in [("prefix", "fps-limit = 4", "fps-limit = 40\n"),
                                       ("bytes", "# Café", "# Cafe\u{301}\n"),
                                       ("CRLF", "a = 1\r\n", "b = 2\n")] {
            profile.text = other
            row = LibraryEntry(title: "legacy", config: config)
            let expected = config + (name == "CRLF" ? "" : "\n") + other
            check(name, moveOldFields(&row) && row.config == nil && profile.text.utf8.elementsEqual(expected.utf8))
        }

        let invalid = Data([0xff, 0xfe, 0x41])
        let url = profile.url!
        try invalid.write(to: url)
        row = saved
        let changed = moveOldFields(&row)
        let raw = try Data(contentsOf: url)
        check("unreadable profile", !changed && row == saved && raw == invalid)
        try FileManager.default.removeItem(at: url)
        check("missing profile", moveOldFields(&row) && row.config == nil && profile.get("fps-limit") == "40")
        // A completed edit replaces the whole profile, even if migration or its library save failed.
        let library = LibraryModel.shared
        let manual = "fps-limit = 60\nenv.MADEIRA_FRAMEGEN = 0\nmetalfx-upscale = 2\n"
        for (name, text) in [("clear", ""), ("other", existing), ("manual", manual), ("conflict", "")] {
            row = saved
            profile.text = name == "conflict" ? manual : existing
            GameProfile.reject = name != "conflict"
            _ = moveOldFields(&row)
            GameProfile.reject = false
            library.entries = [row]
            saveConfig(text, for: 0)
            row = library.entries[0]
            check("edit " + name, !moveOldFields(&row) && profile.text == text)
        }
        profile.text = manual
        library.entries = [saved]
        GameProfile.reject = true
        saveConfig("", for: 0)
        check("edit refused", library.entries == [saved] && profile.text == manual)
        GameProfile.reject = false
        library.reject = true
        saveConfig("", for: 0)
        check("library refused", library.entries == [saved] && profile.text.isEmpty)
        library.reject = false
        saveConfig("", for: 0)
        row = library.entries[0]
        check("repeat clear", !moveOldFields(&row) && profile.text.isEmpty)

        // Removing one override must not discard other pending migration work.
        let scale = "metalfx-upscale"
        for state in ["fx", "trio", "off", "write", "lib"] {
            let conflict = state == "fx" || state == "trio"
            profile.text = conflict ? manual : existing
            var legacy = state == "fx" ? LibraryEntry(title: "legacy", metalFXUpscale: 1.5) : saved
            legacy.avx = true
            row = legacy
            GameProfile.reject = state == "write" || state == "off"
            _ = moveOldFields(&row)
            GameProfile.reject = false
            if state == "lib" { row = legacy }
            library.entries = [row]
            if state == "write" || state == "lib" {
                setLine(0, scale, "fit")
                check("selected " + state, profile.get(scale) == "fit" && library.entries[0].metalFXUpscale == nil)
            }
            GameProfile.writes = 0
            setLine(0, scale, "")
            row.metalFXUpscale = nil
            var reopened = library.entries[0]
            let kept = reopened == row && (state != "off" || GameProfile.writes == 0)
            _ = moveOldFields(&reopened)
            check("off " + state, kept && profile.get(scale) == nil && profile.get("fps-limit") == "60")
        }
        profile.text = manual
        library.entries = [saved]
        GameProfile.requests = 0
        setLine(0, "fps-limit", "60")
        check("ordinary line", GameProfile.requests == 1 && library.entries == [saved])
        GameProfile.reject = true
        setLine(0, scale, "")
        check("off refused", library.entries == [saved] && profile.get(scale) == "2")
        GameProfile.reject = false
        try invalid.write(to: url)
        setLine(0, scale, "")
        let intact = try Data(contentsOf: url)
        check("off unreadable", library.entries == [saved] && intact == invalid)

        let keptLines = "# metalfx-upscale = 2\r\n\nkey = old\nmetalfx-upscale-extra = 原文\n"
        for name in ["text", "trio"] {
            for failure in ["write", "lib"] {
                profile.text = existing
                var legacy = name == "text" ? LibraryEntry(title: "legacy") : saved
                legacy.config = "  metalfx-upscale = 1.5\n" + keptLines + "metalfx-upscale = 2"
                row = legacy
                GameProfile.reject = failure == "write"
                _ = moveOldFields(&row)
                library.entries = [legacy] // Neither failed attempt committed the migration.
                if GameProfile.reject {
                    setLine(0, scale, "fit")
                    check("raw refused " + name, library.entries == [legacy] && profile.text == existing)
                    GameProfile.reject = false
                }
                setLine(0, scale, "fit")
                legacy.config = keptLines
                legacy.metalFXUpscale = nil
                let selected = library.entries == [legacy] && profile.get(scale) == "fit"
                    && library.entries[0].config?.utf8.elementsEqual(keptLines.utf8) == true
                setLine(0, scale, "")
                row = library.entries[0]
                _ = moveOldFields(&row)
                check("raw " + name + " " + failure, selected && profile.get(scale) == nil
                      && profile.text.utf8.starts(with: (keptLines + existing).utf8))
            }
        }

        // A failed migration can leave the old inline scale adjacent to
        // a game-specific opt-out. Resetting the scale must preserve it.
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
            let off = "env.GLADIOS_FEX_SCALAR = 0\n"
            let original = "metalfx-upscale = 1.5" + separator + off
            let prefix = (separator == "\n" || separator == "\r\n") ? "" : separator
            profile.text = existing
            let legacy = LibraryEntry(title: "legacy", config: original)
            library.entries = [legacy]
            setLine(0, scale, "fit")
            let fromEntry = library.entries[0].config == prefix + off
            profile.text = original
            profile.set(scale, nil)
            let fromFile = profile.text == prefix + off
            let description = String(reflecting: separator)
            check("kept inline FEX override " + description, fromEntry)
            check("kept profile FEX override " + description, fromFile)
        }

        for withRule in [false, true] {
            row = saved
            profile.text = manual
            GameRecommendations.rule = withRule ? GameRecommendation() : nil
            _ = GameRecommendations.reset(&row)
            check("reset \(withRule)", !moveOldFields(&row) && profile.text == (GameRecommendations.rule?.fileText ?? ""))
        }
        row = saved
        profile.text = manual
        GameProfile.reject = true
        _ = GameRecommendations.reset(&row)
        check("reset refused", row == saved && profile.text == manual)
        if failed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="deck-migration-") as tmp:
    test, exe = Path(tmp) / "Probe.swift", Path(tmp) / "probe"
    test.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1",
                    "-whole-module-optimization", "-num-threads", "1", test, app / "MadeiraConfig.swift", "-o", exe], check=True)
    sys.exit(subprocess.run([exe, tmp], timeout=30).returncode)
