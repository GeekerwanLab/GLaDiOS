#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the restored Settings launch without starting a game or opening a profile file."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
view = (app / "ContentView.swift").read_text()
library = (app / "Library.swift").read_text()


def section(text, start, end="\n    }"):
    index = text.index(start)
    return text[index:text.index(end, index + len(start))]


fixture = r"""
import Foundation
struct DockGame { let id: Int, library = "lib", installDir: String }
struct LibraryEntry {
    var steamAppID: Int?, steamStart: String?, steamLaunchOption: Int?
    var config: String?, metalFXUpscale: Double?
    var relativePath = "old", arguments = ""
    var windowsPath: String { relativePath }
""" + section(library, "    var startsSteamGameDirectly:", "\n") + "\n" + section(library, "    var gameConfigText:") + r"""
    }
}
struct Library {
    var entries: [LibraryEntry]
""" + section(library, "    func steamEntry(_ game:", "        var entry = LibraryEntry(title: title ??") + r"""
        fatalError("Settings must not create a new entry")
    }
}
struct GameProfile {
    let windowsPath: String
    var hasSettings: Bool { windowsPath == "lib/common/with-settings" }
}
struct Log { func log(_ text: String) {} }
@main final class Host {
    var library = Library(entries: [])
    let logStore = Log()
    var launches = 0
    var captured: LibraryEntry?
    func startDock(_ game: DockGame, compactPool: Bool, profile: LibraryEntry? = nil) {
        precondition(compactPool)
        launches += 1
        captured = profile
    }
""" + section(view, "    private func startDockFromSettings(") + r"""
    }
    static func main() {
        let host = Host()
        func check(_ entry: LibraryEntry, pass: Bool, folder: String = "new") {
            host.library.entries = [LibraryEntry(steamAppID: 2, steamLaunchOption: 8), entry]
            let count = host.launches
            host.startDockFromSettings(DockGame(id: 1, installDir: folder), compactPool: true)
            precondition(host.launches == count + 1 && (host.captured != nil) == pass)
            if let profile = host.captured {
                precondition(profile.steamAppID == 1 && profile.relativePath == "lib/common/" + folder)
                precondition(profile.steamLaunchOption == entry.steamLaunchOption && profile.arguments == entry.arguments)
            }
        }
        check(.init(steamAppID: 1), pass: false)
        check(.init(steamAppID: 1, arguments: " \t\n"), pass: false)
        check(.init(steamAppID: 1, steamLaunchOption: 0), pass: true)
        check(.init(steamAppID: 1, steamLaunchOption: 9, arguments: "-lang zh"), pass: true)
        check(.init(steamAppID: 1, arguments: "-title 中文"), pass: true)
        check(.init(steamAppID: 1, config: "flag = 1"), pass: true)
        check(.init(steamAppID: 1), pass: true, folder: "with-settings")
        check(.init(steamAppID: 1, steamStart: "game", steamLaunchOption: 9), pass: false)
        check(.init(steamAppID: 3, arguments: "-other"), pass: false)
        print("PASS Settings forwarded the correct Dock profile in \(host.launches) cases")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="gladios-dock-profile-") as tmp:
    source, exe = Path(tmp) / "Profile.swift", Path(tmp) / "check"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    "-j1", source, "-o", exe], check=True)
    subprocess.run([exe], timeout=10, check=True)
