# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""macOS + Xcode: python3 -B Tests/Runtime/recent_play.py <restored-source-root>."""
from pathlib import Path
import subprocess
import sys
import tempfile

library = (Path(sys.argv[1]) / "app/Madeira/Library.swift").read_text()


def span(start, end):
    i = library.index(start)
    return library[i:library.index(end, i + len(start))]


# Keep the launch stamp and the profile's row selection. Reject writes without running a game.
state = next((line for line in library.splitlines() if line.startswith("    private var sessionPlay:")), "")
swift = """
import Foundation
struct Entry { let id = UUID(); var lastPlayed: Date? }
enum TouchControlsModel { static let shared = 0 }
@main final class Model {
    var entries = [Entry]()
    var current: UUID?, deckTool: Int?
    var reject = false
    var writes = 0
    var attempted: Date?
    func save(_ entry: Entry) {
        writes += 1
        if writes == 1 { attempted = entry.lastPlayed }
        if !reject, let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry }
    }
""" + state + """
    func start(_ entry: Entry, remember: Bool) {
        current = entry.id
""" + span("        if remember { var played = entry;", "        launchDismissLogged = false") + """
    }
""" + span("    func saveCurrentProfile() {", "            let controlsChanged = ") + """
            _ = controls
            save(entry)
        }
    }
    static func main() {
        var failed = false
        for prior: Date? in [nil, Date(timeIntervalSince1970: 50)] {
            for mode in ["ok", "retry", "twice", "held", "changed", "other", "untracked", "tool"] {
                let m = Model(), a = Entry(lastPlayed: prior), b = Entry(lastPlayed: prior)
                m.entries = [a, b]
                m.reject = mode != "ok"
                m.start(a, remember: true)
                let changed = Date(timeIntervalSince1970: 100)
                if mode == "changed" { m.entries[0].lastPlayed = changed }
                if mode == "other" { m.current = b.id }
                if mode == "untracked" { m.start(a, remember: false) }
                if mode == "tool" { m.deckTool = 1 }
                if mode == "twice" { m.saveCurrentProfile() }
                m.reject = mode == "held"
                m.saveCurrentProfile()
                var expected = prior
                if ["ok", "retry", "twice"].contains(mode) { expected = m.attempted }
                if mode == "changed" { expected = changed }
                let ok = m.attempted != nil && m.entries[0].lastPlayed == expected && m.entries[1].lastPlayed == prior
                    && m.writes == (mode == "tool" ? 1 : mode == "twice" ? 3 : 2)
                print(ok ? "PASS" : "FAIL", mode, prior == nil ? "first" : "repeat")
                if !ok { failed = true }
            }
        }
        if failed { exit(1) }
    }
}
"""
with tempfile.TemporaryDirectory() as tmp:
    source, exe = Path(tmp) / "Recent.swift", Path(tmp) / "recent"
    source.write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-j1",
                    "-whole-module-optimization", "-num-threads", "1", source, "-o", exe], check=True)
    sys.exit(subprocess.run([exe], cwd=tmp, timeout=30).returncode)
