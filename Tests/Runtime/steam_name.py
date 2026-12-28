# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run with python3 -B Tests/Runtime/steam_name.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"


def part(file, start, stop):
    text = (app / f"{file}.swift").read_text()
    i = text.index(start)
    return text[i:text.index(stop, i)]


fields = part("Library", "    var steamAppID:", "    /// How a Steam game starts")
edit = part("BCDGamePageLive", '        case "title":', '        case "storeart":')
project = part("BCDLiveStore", "        var game = BCDGame(id: BCDLiveID.steam(item.id)", "        // Installed in a Steam")
editor = part("BCDGamePage", "private struct BCDGameTextPage: View", "\n}")
if "private func commit() {" in editor:
    if editor.count("action: commit)") != 2:
        raise ValueError("Save and controller must use the same commit action")
    initial = editor.split("_originalSteamTitle = State(initialValue: ", 1)[1].split(")\n", 1)[0]
    commit = "let originalSteamTitle: String? = " + initial.replace("setting.value", '"A"')
    commit += editor.split("private func commit() {", 1)[1].split("\n    }", 1)[0]
else:
    commit = editor.split('Button("Save") { ', 1)[1].split(" }", 1)[0]

matcher = part("BCDStore", "struct BCDTitleMatch {", "\n}") + "\n}"
duo = part("BCDLibraryView", "struct BCDDuoLibraryView: View {", "        return sort.sorted(list)")
duo = duo[duo.index("        let words = query.trimmingCharacters(in: .whitespaces)"):]
fixture = """
import Foundation
struct LibraryEntry: Codable {
    var title: String
""" + fields + """
}
struct BCDGame {
    enum Store { case steam, local }
    var deckSteamID: Int? { store == .steam ? id : nil }
    var id: Int, title: String, store: Store, state: Int, size: Int
    var isWindowsDesktop = false, searchAliases = [String]()
}
struct BCDLiveStore {
    static let shared = Self()
    var lastSteamNames = [42: "目录"]
}
enum BCDLiveID { static func steam(_ id: Int) -> Int { id } }
enum BCDSteamNames {
    // Capture the alias inputs without using a live catalog.
    static func aliases(_ id: Int, raw: String?, installed: String?, alternate: String?) -> [String] {
        [raw, installed, alternate].compactMap { $0 }
    }
}
func card(_ entry: LibraryEntry?, _ title: String) -> BCDGame {
    struct Label { let name: String }
    let installed: Label? = Label(name: "Install")
    let item = (id: 42, name: title, owned: Optional(Label(name: "Raw")))
    let state = 0, size = 0
""" + project + """
    return game
}
func rename(_ entry: inout LibraryEntry, _ value: String, setting: String = "title") {
    let game = card(entry, "目录")
    func change(_ game: BCDGame, _ edit: (inout LibraryEntry) -> Void) { edit(&entry) }
    switch setting {
""" + edit + """
    default: fatalError()
    }
}

""" + matcher + """
struct StoreFixture { let actions: Any? }
func duoFind(_ game: BCDGame, _ catalog: String, _ query: String) -> Bool {
    let store = StoreFixture(actions: BCDLiveStore(lastSteamNames: [game.id: catalog]))
    var list = [game]
""" + duo + """
    return !list.isEmpty
}

var passed = true
@MainActor func check(_ key:String, _ value:Bool) {
    print(value ? "PASS":"FAIL", key)
    if !value { passed = false }
}
let old = Data(#"{"steamAppID":42,"title":"Legacy"}"#.utf8)
var entry = try JSONDecoder().decode(LibraryEntry.self, from: old)
rename(&entry, "Legacy")
let legacy = card(entry, "目录")
check("legacy", legacy.title == "目录" && legacy.searchAliases.contains("Legacy"))
rename(&entry, "  我的收藏  ")
rename(&entry, " ")
entry = try JSONDecoder().decode(LibraryEntry.self, from: JSONEncoder().encode(entry))
let updated = card(entry, "New catalog")
check("manual", updated.title == "我的收藏")
check("aliases", updated.searchAliases == ["Raw", "Install", "New catalog"])
for (title, short) in [("新雪❄️１２３", "新雪"), ("赛车🏎️：赛季", "赛车"), ("飞行🛩️", "飞行"), ("游戏™️ 2", "游戏")] {
    var renamed = card(entry, title)
    for query in [short, title, entry.title] {
        check("Duo " + query, duoFind(renamed, title, query))
    }
    renamed.store = .local
    check("local " + short, !duoFind(renamed, title, short))
}
rename(&entry, "目录")
check("reset", card(entry, "Later catalog").title == "Later catalog")
var local = LibraryEntry(title: "Local")
rename(&local, "Updated")
check("local", local.title == "Updated")

// The field opened on A. While its draft stayed alive the library acquired a new title.
func afterRefresh(_ draft: String, steamTitle: Bool = true) -> String {
    var entry = LibraryEntry(title: "目录", steamAppID: steamTitle ? 42 : nil)
    func save(_ value: String) { rename(&entry, value) }
    func cancel() {}
    """ + commit + """
    return entry.title
}
check("unchanged-after-refresh", afterRefresh("A") == "目录")
check("whitespace-after-refresh", afterRefresh(" A ") == "目录")
check("edit-after-refresh", afterRefresh("New") == "New")
check("local-after-refresh", afterRefresh("A", steamTitle: false) == "A")
if !passed { exit(1) }
"""

with tempfile.TemporaryDirectory(prefix="steam-name-") as tmp:
    src, exe = Path(tmp) / "main.swift", Path(tmp) / "name"
    src.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-j1", "-whole-module-optimization", "-num-threads", "1",
                    src, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], timeout=15).returncode)
