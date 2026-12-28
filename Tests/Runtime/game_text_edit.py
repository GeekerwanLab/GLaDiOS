# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Replay the restored game text editor with a rejected first library save."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
page = (app / "BCDGamePage.swift").read_text()
live = (app / "BCDGamePageLive.swift").read_text()
library = (app / "Library.swift").read_text()


def span(s, start, stop):
    i = s.index(start)
    return s[i:s.index(stop, i + len(start))]


# Keep the actual Save callback, request guard and all three Live setters.
editor = page[page.index("BCDGameTextPage(setting: setting, prompt: prompt,"):]
save = span(editor, "save: {", ",\n                                    cancel: ").removeprefix("save: ")
expected = "    func expectedTextValue("
helper = span(live, expected, "    /// Changes the entry") if expected in live else ""
source = """
import Foundation
""" + span(library, "enum LaunchArgumentText {", "\n}") + """
}
struct BCDGame {
    enum Store { case local, other }
    var store: Store = .local
    var isWindowsDesktop = false
}
struct Entry {
    var title = "Atlas", arguments = "--foo"
    var workingDirectory: String? = "A"
    var steamAppID: Int?, hasCustomSteamTitle: Bool?
}
struct BCDLiveStore {
    static let shared = Self()
    let lastSteamNames = [Int: String]()
}
struct Live {
""" + helper + """
}
enum BCDGameAction { case set(String, String), other }
struct Setting {
    enum Kind { case text, action }
    var value: String
    var locked: String?
    var kind = Kind.text
}
struct Row { let setting: Setting }
final class Model {
    var game: BCDGame? = BCDGame()
    var backend: Live? = Live()
    var details: Model { self }
    var entry = Entry()
    var reject = true, writes = 0
    func setting(_ id: String) -> Row? {
        let value = id == "title" ? entry.title : id == "workdir" ? entry.workingDirectory ?? "" : entry.arguments
        return Row(setting: Setting(value: value))
    }
""" + span(page, "    func request(_ action: BCDGameAction) {", "        // A first install") + """
        guard case .set(let setting, let value) = action else { return }
        func change(_ game: BCDGame, _ edit: (inout Entry) -> Void) {
            writes += 1
            if !reject { edit(&entry) }
        }
        switch setting {
""" + span(live, '        case "title":', '        case "storeart":') + \
    span(live, '        case "workdir":', '        case "services":') + \
    span(live, '        case "arguments":', '        case let flag where') + """
        default: fatalError()
        }
    }
}

func check(_ id: String, _ draft: String, _ want: String, desktop: Bool = false) {
    let model = Model()
    model.game?.isWindowsDesktop = desktop
    let old = model.setting(id)!.setting.value
    var exits = 0
    func backFromSetting(_ id: String) { exits += 1 }
    let save: (String) -> Void = """ + save + """
    save(draft)
    if old != want {
        precondition(exits == 0 && model.writes == 1)
        model.reject = false
        save(draft)
        precondition(model.writes == 2)
    }
    precondition(exits == 1 && model.setting(id)!.setting.value == want)
}
""" + r"""
check("title", "  远山  ", "远山")
check("workdir", " B ", "B")
check("workdir", " ", "")
check("arguments", "—flag “测试”", "--flag \"测试\"")
check("title", "Desktop", "Windows desktop", desktop: true)
check("title", "", "Atlas")
check("title", " Atlas ", "Atlas")
check("workdir", " A ", "A")
check("arguments", "—foo", "--foo")
check("arguments", "--foo", "--foo")
"""

with tempfile.TemporaryDirectory(prefix="game-text-") as tmp:
    main, exe = Path(tmp) / "main.swift", Path(tmp) / "check"
    main.write_text(source)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-j1", "-num-threads", "1",
                    main, "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=30)
