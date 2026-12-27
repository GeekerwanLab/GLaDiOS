#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Replay a delayed automatic result against the integrated game options in <src>/app/Madeira."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
source = (app / "BCDGamePageLive.swift").read_text()
games = (app / "SteamGames.swift").read_text()
info = (app / "SwiftSteam/Library/SteamAppInfo.swift").read_text()

# Use the same case matching, listing limits and working directory checks as the app.
start = info.index("struct SteamLaunchOption:")
steam = info[start:info.index("\n}", start) + 2] + "\n"
start = games.index("enum SteamDirectStart {")
steam += games[start:games.index("    // MARK: Steam launch option", start)]
start = games.index("    static func programs(in", start)
steam += games[start:games.index("\n    }", start)] + "\n    }\n}\n"


def method(header):
    start = source.index("    private func " + header)
    return source[start:source.index("\n    }", start)] + "\n    }\n"


start = source.index('        case "startwith":')
settings = source[start:source.index('        case "launchoption":', start)]
# Keep the actual async lookup and retain its handle to await both completion orders.
query = method("resolveProgram(")
launch = "        Task { [weak self] in"
assert query.count(launch) == 1 and "programs.removeAll()" in source
query = query.replace(launch, "        task = Task { [weak self] in")
wait = "let options = await query.value"
assert query.count(wait) == 1
query = query.replace(wait, """self?.waiters += 1
                    let options = await query.value
                    if self?.hold == request {
                        await withCheckedContinuation { self?.paused = $0 }
                    }""")
fixture = """
import Foundation
struct BCDGame {}
struct LibraryEntry {
    let steamAppID: Int? = 123
    var relativePath = "fixture"
    var steamStart: String? = "game"
    var startsSteamGameDirectly: Bool { steamStart == "game" }
    var steamProgram: String? = "A.exe"
    var steamProgramSource: String? = "steam"
    var steamProgramArguments: String? = "-old"
    var steamProgramFolder: String? = "old"
}
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    static let drive = URL(fileURLWithPath: CommandLine.arguments[1])
    var current = LibraryEntry()
    var saves = 0
    func save(_ entry: LibraryEntry) { current = entry; saves += 1 }
}
""" + steam + """
@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    var pending: CheckedContinuation<[SteamLaunchOption]?, Never>?
    func launchOptions(appID: Int) async -> [SteamLaunchOption]? {
        precondition(pending == nil)
        return await withCheckedContinuation { pending = $0 }
    }
}
struct LogStore {
    static let shared = LogStore()
    func log(_ text: String) {}
}
@MainActor final class Editor {
    var programs = [Int: [String]]()
    var task: Task<Void, Never>?
    var resolving = [Int: UUID]()
    var programOptions = [Int: Task<[SteamLaunchOption], Never>]()
    var waiters = 0
    var hold: UUID?
    var paused: CheckedContinuation<Void, Never>?
    var onChange: (() -> Void)?
    func entry(for game: BCDGame, readSize: Bool = true) -> LibraryEntry? { LibraryModel.shared.current }
    func appID(_ game: BCDGame) -> Int? { entry(for: game)?.steamAppID }
    func open(_ game: BCDGame) { resolveProgram(game) }
    func set(_ setting: String, _ value: String, _ game: BCDGame) {
        switch setting {
""" + settings + """
        default: fatalError()
        }
    }
""" + method("change(_ game: BCDGame,") + query + method("resolved(") + """
}
@main @MainActor enum Test {
    static func install(_ path: String, _ files: [String]) throws {
        let folder = LibraryModel.drive.appendingPathComponent(path)
        for name in files {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
    }

    static func main() async throws {
        let lib = LibraryModel.shared, lookup = SteamOwnedLibrary.shared
        let folder = LibraryModel.drive.appendingPathComponent("fixture")
        try install("fixture", ["A.exe", "B.exe", "auto/data"])
        for test in ["choose", "choose-back", "unchanged", "no-program", "old-missing", "old-kept", "switch-mode"] {
            let editor = Editor(), game = BCDGame()
            var refreshes = 0
            editor.onChange = { refreshes += 1 }
            lib.current = LibraryEntry()
            lib.saves = 0
            if test == "no-program" {
                lib.current.steamProgram = nil
                lib.current.steamProgramSource = nil
            }
            if test.hasPrefix("old-") {
                lib.current.steamProgram = test == "old-kept" ? "B.exe" : "missing.exe"
                lib.current.steamProgramSource = "choice"
            }
            editor.open(game)
            while !editor.resolving.isEmpty && lookup.pending == nil { await Task.yield() }
            if test == "old-kept" {
                precondition(lookup.pending == nil && lib.saves == 0 && refreshes == 1, test)
                continue
            }
            guard let pending = lookup.pending else { fatalError(test) }
            precondition(editor.programs[123] == ["A.exe", "B.exe"], test)
            if test.hasPrefix("choose") { editor.set("program", "B.exe", game) }
            if test == "choose-back" { editor.set("program", "A.exe", game) }
            if test == "switch-mode" { editor.set("startwith", "", game) }
            pending.resume(returning: [.init(executable: "A.exe", arguments: "-auto", workingDir: "auto")])
            lookup.pending = nil
            while !editor.resolving.isEmpty { await Task.yield() }
            let entry = lib.current
            precondition(refreshes == 1 && lib.saves == (test == "choose-back" ? 2 : 1), test)
            if test.hasPrefix("choose") {
                precondition(entry.steamProgram == (test == "choose" ? "B.exe" : "A.exe") &&
                    entry.steamProgramSource == "choice" && entry.steamProgramArguments == nil &&
                    entry.steamProgramFolder == nil, test)
            } else if test == "switch-mode" {
                precondition(!entry.startsSteamGameDirectly && entry.steamProgramArguments == "-old", test)
            } else {
                precondition(entry.steamProgram == "A.exe" && entry.steamProgramSource == "steam" &&
                    entry.steamProgramArguments == "-auto" && entry.steamProgramFolder == "auto", test)
            }
        }

        // The same app ID can move while metadata is outstanding. Closing
        // suppresses the UI refresh, but the result still belongs to the new folder.
        try install("new", ["C.exe", "new-dir/data"])
        try install("other", ["A.exe"])
        for test in ["same", "move", "closed", "delete", "empty", "unavailable", "same-name"] {
            try install("old", ["A.exe", "old-dir/data"])
            let editor = Editor(), game = BCDGame()
            var changes = 0
            editor.onChange = { changes += 1 }
            lib.current = LibraryEntry(relativePath: "old")
            if test != "same-name" {
                lib.current.steamProgram = nil
                lib.current.steamProgramSource = nil
            }
            lib.saves = 0
            editor.open(game)
            while lookup.pending == nil { await Task.yield() }
            precondition(editor.programs[123] == ["A.exe"], test)
            let moved = ["move", "closed", "unavailable"].contains(test)
            let target = moved ? "new" : (test == "same-name" ? "other" : "old")
            lib.current.relativePath = target
            if test == "closed" { editor.programs.removeAll() }
            if test == "delete" {
                try FileManager.default.removeItem(at: LibraryModel.drive.appendingPathComponent("old/A.exe"))
            }
            let options = [SteamLaunchOption(executable: "A.exe", arguments: "-old", workingDir: "old-dir"),
                           SteamLaunchOption(executable: "C.exe", arguments: "-new", workingDir: "new-dir")]
            let empty = test == "empty" || test == "same-name"
            lookup.pending!.resume(returning: test == "unavailable" ? nil : (empty ? [] : options))
            lookup.pending = nil
            await editor.task!.value
            let entry = lib.current
            let names = test == "delete" ? [] : [moved ? "C.exe" : "A.exe"]
            precondition(entry.relativePath == target && entry.steamProgram == names.first, test)
            precondition(editor.programs[123] == (test == "closed" ? nil : names), test)
            if empty || test == "unavailable" || test == "delete" {
                precondition(entry.steamProgramSource == (names.isEmpty ? nil : "only"), test)
                precondition(entry.steamProgramArguments == nil && entry.steamProgramFolder == nil, test)
            } else {
                precondition(entry.steamProgramSource == "steam", test)
                precondition(entry.steamProgramArguments == (moved ? "-new" : "-old"), test)
                precondition(entry.steamProgramFolder == (moved ? "new-dir" : "old-dir"), test)
            }
            precondition(lib.saves == 1 && changes == (test == "closed" ? 0 : 1), test)
            precondition(editor.resolving.isEmpty && editor.programOptions.isEmpty, test)
        }

        // A launchable manual choice need not appear verbatim in the bounded list.
        for test in ["ordinary", "case", "nested", "capped", "removed", "restored"] {
            let editor = Editor(), game = BCDGame()
            let saved = test == "case" ? "z.exe" : (test == "nested" ? "bin/Z.exe" : "Z.exe")
            try install(test, ["A.exe", test == "nested" ? "Bin/Z.exe" : "Z.exe"])
            if test == "capped" { try install(test, (0..<399).map { "B" + String($0) + ".exe" }) }
            if test == "removed" || test == "restored" {
                try FileManager.default.removeItem(at: LibraryModel.drive.appendingPathComponent(test + "/Z.exe"))
            }
            lib.current = LibraryEntry(relativePath: test, steamProgram: saved, steamProgramSource: "choice")
            lib.saves = 0
            editor.open(game)
            while !editor.resolving.isEmpty && lookup.pending == nil { await Task.yield() }
            precondition((lookup.pending != nil) == (test == "removed" || test == "restored"), test)
            if test == "restored" { try install(test, ["Z.exe"]) }
            lookup.pending?.resume(returning: [.init(executable: "A.exe", arguments: "-store")])
            lookup.pending = nil
            await editor.task!.value
            let entry = lib.current
            if test == "capped" {
                precondition(editor.programs[123]?.count == 400 && editor.programs[123]?.contains(saved) == false)
            }
            if test == "removed" {
                precondition(lib.saves == 1 && entry.steamProgram == "A.exe" && entry.steamProgramSource == "steam" &&
                    entry.steamProgramArguments == "-store" && entry.steamProgramFolder == nil, test)
            } else {
                precondition(lib.saves == 0 && entry.steamProgram == saved && entry.steamProgramSource == "choice" &&
                    entry.steamProgramArguments == "-old" && entry.steamProgramFolder == "old", test)
            }
        }

        // Leaving clears the visible list. A new visit must scan again, even if
        // metadata for the same game is still in flight.
        for oldFirst in [true, false] {
            let editor = Editor(), game = BCDGame()
            var changes = 0
            editor.onChange = { changes += 1 }
            lib.current = LibraryEntry()
            lib.saves = 0
            editor.open(game)
            while lookup.pending == nil { await Task.yield() }
            let first = editor.task!, old = editor.resolving[123]!
            editor.open(game)
            precondition(editor.task == first)
            editor.programs.removeAll()
            try FileManager.default.removeItem(at: folder.appendingPathComponent("B.exe"))
            try install("fixture", ["D.exe"])
            editor.open(game)
            let second = editor.task!
            precondition(first != second)
            while editor.waiters != 2 { await Task.yield() }
            editor.hold = oldFirst ? editor.resolving[123] : old
            lookup.pending!.resume(returning: [
                .init(executable: "B.exe"),
                .init(executable: "D.exe", arguments: "-fresh")
            ])
            lookup.pending = nil
            await (oldFirst ? first : second).value
            while editor.paused == nil { await Task.yield() }
            precondition(editor.programs[123] == ["A.exe", "D.exe"] && editor.programOptions.isEmpty)
            if oldFirst {
                precondition(lib.saves == 0 && changes == 0 && editor.resolving[123] != nil)
            }
            editor.paused!.resume()
            await (oldFirst ? second : first).value
            precondition(editor.programs[123] == ["A.exe", "D.exe"])
            precondition(editor.resolving.isEmpty && lib.saves == 1 && changes == 1)
            precondition(lib.current.steamProgram == "D.exe" && lib.current.steamProgramArguments == "-fresh")
            try FileManager.default.removeItem(at: folder.appendingPathComponent("D.exe"))
            try install("fixture", ["B.exe"])
        }
    }
}
"""
with tempfile.TemporaryDirectory(prefix="gladios-program-") as tmp:
    test, exe = Path(tmp) / "Options.swift", Path(tmp) / "check"
    test.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-j1",
                    "-whole-module-optimization", "-num-threads", "1", test, "-o", exe], check=True)
    subprocess.run([exe, tmp], check=True, timeout=15)
