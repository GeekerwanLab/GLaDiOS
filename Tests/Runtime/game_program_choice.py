#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Replay a delayed automatic result against the integrated game options in <src>/app/Madeira."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(sys.argv[1]) / "app/Madeira/BCDGamePageLive.swift").read_text()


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
wait = "            let options = await query.value"
assert query.count(wait) == 1
query = query.replace(wait, """            self?.waiters += 1
""" + wait + """
            if self?.hold == request {
                await withCheckedContinuation { self?.paused = $0 }
            }""")
fixture = """
import Foundation
struct BCDGame {}
struct LibraryEntry {
    let steamAppID: Int? = 123
    let relativePath = "fixture"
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
enum SteamDirectStart {
    static let mode = "game"
    struct Choice: Sendable { let program: String, arguments: String, folder: String? }
    static func programs(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) ?? ["A.exe", "B.exe"]
    }
    static func choose(_ options: [Choice], installFolder: URL) -> Choice? {
        let installed = programs(in: installFolder)
        return options.first { installed.contains($0.program) }
    }
}
typealias SteamLaunchOption = SteamDirectStart.Choice
@MainActor final class SteamOwnedLibrary {
    static let shared = SteamOwnedLibrary()
    var pending: CheckedContinuation<[SteamDirectStart.Choice]?, Never>?
    func launchOptions(appID: Int) async -> [SteamDirectStart.Choice]? {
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
    func entry(for game: BCDGame) -> LibraryEntry? { LibraryModel.shared.current }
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
    static func main() async throws {
        let lib = LibraryModel.shared, lookup = SteamOwnedLibrary.shared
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
            pending.resume(returning: [.init(program: "A.exe", arguments: "-auto", folder: "auto")])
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

        // Leaving clears the visible list. A new visit must scan again, even if
        // metadata for the same game is still in flight.
        let folder = LibraryModel.drive.appendingPathComponent("fixture")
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
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for name in ["A.exe", "D.exe"] {
                try Data().write(to: folder.appendingPathComponent(name))
            }
            editor.open(game)
            let second = editor.task!
            precondition(first != second)
            while editor.waiters != 2 { await Task.yield() }
            editor.hold = oldFirst ? editor.resolving[123] : old
            lookup.pending!.resume(returning: [
                .init(program: "B.exe", arguments: "", folder: nil),
                .init(program: "D.exe", arguments: "-fresh", folder: nil)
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
            try FileManager.default.removeItem(at: folder)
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
