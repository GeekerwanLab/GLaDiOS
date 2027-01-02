// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

@main
enum WitcherExitTests {
    static func main() {
        let places = SteamLaunchScene.Places(clientRoot: #"C:\Steam"#)
        let launcher = DockProcess(path: #"C:\Steam\steamapps\common\The Witcher 3\REDprelauncher.exe"#,
                                   helper: false, running: false, status: .max, endedAgo: 100, lived: 0.45)
        let game = DockProcess(path: #"\\?\C:\Steam\steamapps\common\The Witcher 3\bin\x64_dx12\witcher3.exe"#,
                               helper: false, running: false, endedAgo: 16, lived: 84.3)
        let client = DockProcess(path: "C:/Steam/steam.exe", helper: false, running: true)
        let original = DockProcessTable(processes: [launcher, game, client])
        let clean = DockHostState(gameRan: true, gameOver: true, finished: true, finishedCleanly: true)
        let bad = DockGameEndRules.Verdict.end(status: .max, file: launcher.fileName, lived: launcher.lived)
        let good = DockGameEndRules.Verdict.renderedCleanExit(file: game.fileName, lived: game.lived)
        var tests = 0
        func check(_ table: DockProcessTable, steamID: Int? = 292030, host: DockHostState? = nil,
                   asked: Bool = false, rendered: Bool = true, enabled: Bool = true,
                   changed: Bool = false, line: UInt = #line) {
            var calls = 0, reads = 0
            let prior = DockGameEndRules.verdict(table, places: places, grace: 10, anyStatus: asked,
                                                 rendered: rendered, closeRenderedCleanExit: enabled) {
                calls += 1
                return host ?? clean
            }
            let actual = DeckWitcherExit.verdict(table, steamID: steamID, places: places,
                                                grace: 10, anyStatus: asked, rendered: rendered,
                                                closeRenderedCleanExit: enabled) {
                reads += 1
                return host ?? clean
            }
            precondition(!changed || prior == bad, "fixture no longer reproduces launcher error at \(line)")
            precondition(actual == (changed ? good : prior), "unexpected exit verdict at \(line)")
            precondition(calls == reads && reads <= 1, "changed host polling at \(line)")
            tests += 1
        }
        func change(_ edit: (inout DockProcessTable) -> Void, line: UInt = #line) {
            var table = original
            edit(&table)
            check(table, line: line)
        }
        check(original, changed: true)
        check(DockProcessTable(processes: [game, launcher]), changed: true)
        check(original, steamID: 1091500)
        check(original, steamID: nil)
        check(original, asked: true)
        check(original, rendered: false)
        check(original, enabled: false)
        for key in [\DockHostState.gameRan, \.gameOver, \.finished, \.finishedCleanly] {
            var host = clean
            host[keyPath: key] = false
            check(original, host: host)
        }
        change { $0.untracked = 1 }
        change { $0.complete = false }
        change { $0.processes[0].lived = 12 }
        change { $0.processes[0].status = 0xc0000005 }
        change { $0.processes[0].endedAgo = 75 }
        change { $0.processes[0].crashReported = true }
        change { $0.processes[1].path = #"C:\Other\bin\x64_dx12\witcher3.exe"# }
        change { $0.processes[1].path = #"C:\Steam\steamapps\common\The Witcher 3\bin\x64\witcher3.exe"# }
        change { $0.processes[1].status = 0xc0000005 }
        change { $0.processes[1].status = 1 }
        change { $0.processes[1].crashReported = true }
        change { $0.processes[1].running = true }
        change { $0.processes[1].endedAgo = 4; $0.processes[1].lived = 96 }
        change { $0.processes[1].lived = 7; $0.processes[0].endedAgo = 23 }
        change { $0.processes.append(game) }
        change { $0.processes.append(launcher) }
        change { $0.processes.append(DockProcess(path: "", helper: false, running: false)) }
        change { $0.processes.append(DockProcess(path: #"D:\other.exe"#, helper: false, running: false)) }
        print("Witcher 3 DX12 exit handoff and guard tests passed (\(tests))")
    }
}
