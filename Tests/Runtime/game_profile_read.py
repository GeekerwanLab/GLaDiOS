#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check one local profile read per details build. Pass the restored source root."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
page = (app / "BCDGamePageLive.swift").read_text()
profiles = (app / "GameProfiles.swift").read_text()


def span(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i + len(start))]


# Retain the real URL, text, parse, get and set paths under a temporary root.
profile = span(profiles, "struct GameProfile {", "    // MARK: The curated switches")
root = "FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first"
assert profile.count(root) == 1
profile = profile.replace(root, "URL(string: CommandLine.arguments[1])")
profile = profile.replace("String(contentsOf: u,", "String(contentsOf: Self.reading(u),")
parse = "static func parse(_ text: String) -> [String: String] {"
profile = profile.replace(parse, parse + "\n        parses += 1")
fixture = profiles[:profiles.index("import SwiftUI")] + """
enum CoverStore { static func stableHash(_ path: String) -> UInt64 { path == "a" ? 1 : 2 } }
@MainActor
""" + profile + """
    static var reads = 0, parses = 0
    static func reading(_ url: URL) -> URL { reads += 1; return url }
}

struct BCDGameChoice { let value: String, label: String }
struct BCDGameSetting {
    enum Kind { case choice([BCDGameChoice]) }
    let id: String, title: String, kind: Kind, value: String, defaultValue: String, note: String
}
@main @MainActor enum Test {
""" + span(page, "    private static func line(_ key:", "\n    }") + """
    }
    static func render(_ path: String, text: String, value: String, count: Int) {
        GameProfile.reads = 0
        GameProfile.parses = 0
""" + span(page, "        let profile = GameProfile(windowsPath: path)", "        d.program = program(entry)") + """
        let row = line("item", "Sample", profile, [], note: "")
        precondition(row.value == value && profile.get("empty") == nil)
        precondition(profile.values.count == count && profile.hasSettings == (count > 0))
        precondition(profile.text.utf8.elementsEqual(text.utf8))
        precondition(GameProfile.reads == 1 && GameProfile.parses == 1,
                     "reads=\\(GameProfile.reads) parses=\\(GameProfile.parses)")
    }
    static func main() throws {
        let a = GameProfile(windowsPath: "A"), b = GameProfile(windowsPath: "B")
        let first = "# Sample\\r\\nitem = old\\r\\nitem = one\\r\\nempty = \\r\\n"
        try Data(first.utf8).write(to: a.url!)
        render("A", text: first, value: "one", count: 2)
        render("B", text: "", value: "", count: 0)
        b.text = "item = two"
        render("B", text: "item = two\\n", value: "two", count: 1)
        render("A", text: first, value: "one", count: 2)
        b.set("item", "changed")
        precondition(b.get("item") == "changed")
        render("B", text: b.text, value: "changed", count: 1)
        a.text = ""
        render("A", text: "", value: "", count: 0)
        a.text = "item = restored"
        render("A", text: "item = restored\\n", value: "restored", count: 1)
        print("PASS local game profile reads")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="gladios-game-profile-") as tmp:
    src, exe = Path(tmp) / "Read.swift", Path(tmp) / "check"
    src.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                    "-j1", src, app / "MadeiraConfig.swift", "-o", exe], check=True)
    subprocess.run([exe, Path(tmp).as_uri()], timeout=10, check=True)
