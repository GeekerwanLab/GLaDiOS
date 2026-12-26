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
    static var directory: URL? { LibraryModel.root }
""" + part("GameProfiles", "    static func stem(", "    /// The whole file") + """
}
""" + part("GameRecommendationsList", "struct GameRecommendationMatch:", "\n}") + """
}
typealias GameRecommendation = Int
struct GameRecommendationList {
    struct Rule {
        let recommendation: Int
        let match: GameRecommendationMatch?
    }
    let rules: [Rule]
}
enum GameRecommendations {
    static let active = GameRecommendationList(rules: [
        .init(recommendation: 1, match: .init(steamAppIDs: [10])),
        .init(recommendation: 2, match: .init(steamFolders: ["folder11"])),
        .init(recommendation: 3, match: .init(programs: [
            .init(name: "play.exe", steam: true, beside: "client.dll", notBeside: "old.dll")]))
    ])
""" + part("GameRecommendations", "    static func steamCommonFolder(")
        + "\nextension GameRecommendations {\n"
        + part("GameRecommendationsApply", "    static func driveFileExists(", "// MARK: - A heavy game")
        + "\n@MainActor final class LibraryStore {\n"
        + part("BCDStore", "    func applySteamBadges(", "    #endif") + """
    var inGame = false
    var storage: [Game] = []
    let objectWillChange = Signal()
    let deck = Cards()
}
""")
    out = Path(temp) / "badges"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", types,
                    root / "App/Integration/DeckSteamBadges.swift",
                    root / "Tests/Runtime/SteamBadges.swift", "-o", out], check=True)
    subprocess.run([out], check=True, timeout=15)
