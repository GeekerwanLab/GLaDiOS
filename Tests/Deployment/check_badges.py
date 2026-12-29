#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Exercise Steam display metadata against the restored rule and filesystem code."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]) / "app/Madeira"


def part(unit, start, end=None):
    text = (app / (unit + ".swift")).read_text()
    i = text.index(start)
    return text[i:text.index(end, i) if end else None]


binding = part("BCDLiveStore", "private func steamGame(", "let pictures = steamArt(")
assert "deckBadges.cached(query)" in binding and "installed?.installed == true" in binding
assert "drivePrograms" not in binding and "Self.autoTuned(" not in binding
assert "if running { deckBadges.pause() }" in (app / "BCDLiveStore.swift").read_text()
with tempfile.TemporaryDirectory(prefix="ideck-badges-") as temp:
    types = Path(temp) / "Match.swift"
    types.write_text("""
import Foundation
enum CoverStore {
""" + part("GameFiles", "    static func stableHash(", "    private static func url(for title:") + """
}
struct GameProfile {
    let windowsPath: String
    static var directory: URL? {
        let base = LibraryModel.root
""" + part("GameProfiles", '        let dir = base.appendingPathComponent("GameConfigs"', "    /// The whole file") + """
}
""" + part("GameRecommendationsList", "struct GameRecommendationMatch:", "/// The switches")
        + part("GameRecommendationsList", "struct GameRecommendationList {", "// MARK: - Reading JSON") + """
enum RecommendationsStore {
    static func initialList() -> GameRecommendationList {
        var rules: [GameRecommendationList.Rule] = []
        func add(_ id: String, _ match: GameRecommendationMatch) {
            let entry = GameRecommendation(id: id, title: id, version: 1, config: "")
            rules.append(.init(recommendation: entry, match: match))
        }
        add("id", .init(steamAppIDs: [10]))
        add("folder", .init(steamFolders: ["folder11"]))
        add("file", .init(programs: [
            .init(name: "play.exe", steam: true, beside: "client.dll", notBeside: "old.dll")]))
        return GameRecommendationList(version: 1, generated: "", origin: .builtIn, rules: rules)
    }
}
extension GameRecommendations {
"""
        + part("GameRecommendationsApply", "    static func driveFileExists(", "// MARK: - A heavy game")
        + "\n@MainActor final class LibraryStore {\n"
        + part("BCDStore", "    func applySteamBadges(", "    #endif") + """
    var inGame = false
    var storage: [Game] = []
    let objectWillChange = Signal()
    let deck = Cards()
}
""")
    # Count entries into the original matcher, including its directory-only path.
    matcher = Path(temp) / "GameRecommendations.swift"
    text = (app / matcher.name).read_text()
    start = "        let path = windowsPath.replacingOccurrences"
    assert text.count(start) == 1
    matcher.write_text(text.replace(start, "        LibraryModel.matches.signal()\n" + start))
    out = Path(temp) / "badges"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", root/"Core/DeckLanguage.swift", types,
                    matcher,
                    root / "App/Integration/DeckSteamBadges.swift",
                    root / "Tests/Runtime/SteamBadges.swift", "-o", out], check=True)
    subprocess.run([out], check=True, timeout=15)
