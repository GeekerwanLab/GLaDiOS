// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

@main
enum Trial {
    static let memory: UInt64 = 7_655 << 20
    static let series: String? = "674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c"

    static func checkExit(_ enabled: Bool) {
        let root = #"C:\Program Files (x86)\Steam"#
        let game = DockProcess(path: root + #"\steamapps\common\Red Dead Redemption 2\RDR2.exe"#,
                               helper: false, running: false, endedAgo: 11, lived: 600)
        let clean = DockHostState(gameRan: true, gameOver: true, finished: true, finishedCleanly: true)
        func finish(_ table: DockProcessTable, close: Bool = enabled, host: DockHostState = clean,
                    rendered: Bool = true, observed: Bool = false) -> DockGameEndRules.Verdict {
            let places = SteamLaunchScene.Places(clientRoot: root)
            let recovered = DeckDockRecorder.recovered(table, places: places, drewFrames: observed)
            return DockGameEndRules.verdict(recovered ?? table, places: places, grace: 10, rendered: rendered,
                                            closeRenderedCleanExit: close || recovered != nil) { host }
        }
        let ended = DockProcessTable(processes: [game])
        precondition(finish(ended) == .renderedCleanExit(file: "rdr2.exe", lived: 600))
        precondition(finish(ended, close: false) == .none && finish(ended, rendered: false) == .none)
        var failed = clean
        failed.finishedCleanly = false
        precondition(finish(ended, host: failed) == .none)
        var other = game
        other.running = true
        guard case .wait = finish(.init(processes: [game, other])) else { fatalError("live game") }
        guard case .wait = finish(.init(processes: [game], untracked: 1)) else { fatalError("incomplete table") }
        var crash = game
        crash.status = 0xc0000005
        guard case .end(let code, _, _) = finish(.init(processes: [crash])), code == crash.status
        else { fatalError("crash status") }

        // The video reporter failed during startup. A sibling game ran on,
        // rendered and exited cleanly. Never use the reporter as its status.
        let dir = root + #"\steamapps\common\Example\"#
        let main = DockProcess(path: dir + "Example.exe", helper: false, running: false,
                               endedAgo: 11, lived: 322)
        let recorder = DockProcess(path: dir.lowercased() + "CRS-VIDEO.EXE", helper: false,
                                   running: false, status: 0xc0000409, endedAgo: 330, lived: 0.5)
        let pair = DockProcessTable(processes: [recorder, main])
        let recovered = DockGameEndRules.Verdict.renderedCleanExit(file: "example.exe", lived: 322)
        precondition(finish(pair, close: false, observed: true) == recovered)
        precondition(finish(pair, host: failed, observed: true) == .none)
        guard case .wait = finish(.init(processes: [main, recorder, other]), observed: true)
        else { fatalError("another game process is live") }
        guard case .wait = finish(.init(processes: [main, recorder], complete: false), observed: true)
        else { fatalError("truncated process table") }
        guard case .wait = finish(.init(processes: [main, recorder], untracked: 1), observed: true)
        else { fatalError("untracked process") }
        var waiting = clean
        waiting.finished = false
        guard case .wait = finish(pair, host: waiting, observed: true) else { fatalError("host still live") }
        var recent = main
        recent.endedAgo = 9
        guard case .wait = finish(.init(processes: [recorder, recent]), observed: true)
        else { fatalError("grace period") }
        var missing = recorder
        missing.status = 0xc0000135
        precondition(finish(.init(processes: [main, missing]), observed: true) == recovered)
        let bad = DockGameEndRules.Verdict.end(status: recorder.status, file: "crs-video.exe", lived: 0.5)
        precondition(finish(pair, close: false) == bad)
        precondition(finish(pair, rendered: false) == bad)
        var unrelated = recorder
        unrelated.path = dir + #"tools\crs-video.exe"#
        precondition(finish(.init(processes: [main, unrelated]), observed: true) == bad)
        var late = recorder
        late.endedAgo = 12
        precondition(finish(.init(processes: [late, main]), observed: true) == bad)
        var faulty = main
        faulty.status = 0xc0000005
        precondition(finish(.init(processes: [recorder, faulty]), observed: true) ==
                     .end(status: faulty.status, file: "example.exe", lived: 322))
        var child = recorder
        child.path = dir + "child.exe"
        child.endedAgo = 331
        precondition(finish(.init(processes: [main, recorder, child]), observed: true) == bad)
        precondition(finish(.init(processes: [main, child]), observed: true) ==
                     .end(status: child.status, file: "child.exe", lived: 0.5))
    }

    static func main() throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[1])
        let list = try RecommendationsFile.parse(Data(contentsOf: file))
        let rule = list.rules.first { $0.id == "rdr2-steam" }!
        precondition(rule.version == 17 && rule.match?.steamAppIDs == [1174180])
        GameRecommendations.deviceRAMBytes = memory
        let recommendation = rule.recommendation(build: 1023)
        precondition(recommendation.fpsMode == 3 && recommendation.fastSync == true)
        let stock = recommendation.fileText
        let original = MadeiraConfig.parse(stock)
        let updates = [
            "env.MADEIRA_POOL_HEAD_RESERVE_MB": "192", "env.MADEIRA_BG_QOS_DELAY_S": "60",
            "swap-min-mb": "2", "swap-images": "1", "adaptive-gpu-pressure": "1",
            "rdr2-visible-frames": "1", "env.MADEIRA_ARENA_GUARD": "1", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT": "1"
        ]
        let expected = original.merging(updates) { _, new in new }
        let app = 1174180
        let envKeys = updates.keys.filter { $0.hasPrefix("env.") }.map { String($0.dropFirst(4)) }
        for name in envKeys { unsetenv(name) }
        let mode = "MADEIRA_EXTENDED_MODES"
        let modeKey = "env." + mode
        unsetenv(mode)
        unsetenv("MADEIRA_ENV_LOCKED")
        func render(_ text: String, ram: UInt64 = memory, kit: String? = series,
                    global: [String: String] = [:], tuned: Set<String> = [], env: [String: String] = [:],
                    pixels: Int? = nil) -> String? {
            DeckPartnerPlan.redDeadSettings(active: text, global: Set(global.keys), tuned: tuned,
                                            memory: ram, series: kit, environment: env, displayPixels: pixels)
        }
        let text = render(stock)!
        precondition(MadeiraConfig.parse(text) == expected && expected["swap-mb"] == "8192")
        precondition(expected["replay-split"] == "0" && expected["env.MADEIRA_POOL_RECYCLE_IMAGES"] == "1")
        precondition(render(text) == nil && render("") == nil && render(stock + "\n") == nil)
        precondition(render(stock, kit: nil) == nil && render(stock, kit: "other") == nil)
        precondition(render(stock, ram: 6 << 30) == nil && render(stock, ram: 9 << 30) == nil)
        precondition(render(stock, ram: 7 << 30) != nil && render(stock, ram: 8 << 30) != nil)
        precondition(render(stock.replacingOccurrences(of: "swap-images = 0", with: "swap-images = 1")) == nil)
        precondition(render("x\u{0}\n" + stock) == nil)
        for key in Array(updates.keys) + ["rdr2-fex", "swap-min-kb", "env.MADEIRA_SWAP_COVERAGE"] {
            precondition(render(stock, global: [key: "0"]) == nil && render(stock, tuned: [key]) == nil)
            precondition(render(key + " = \n" + stock) == nil)
            precondition(render("# test\r" + key.lowercased() + "=0\n" + stock) == nil)
            precondition(render(stock + key + " = 0\n") == nil)
        }
        for name in envKeys {
            precondition(render(stock, env: [name: ""]) == nil)
            precondition(render(stock, env: ["MADEIRA_ENV_LOCKED": "x, " + name.lowercased()]) == nil)
        }
        // The saved 960x720 mode has more pixels than the 15 Pro Max's light
        // desktop. A custom profile still needs it but gets no memory preset.
        let light = 1160 * 536
        let custom = "# customized\nenv.DXMT_WSI_MODE_TABLE = 1"
        let extended = custom + "\n" + modeKey + " = 1\n"
        precondition(render(stock, pixels: light) == text + modeKey + " = 1\n")
        precondition(render(stock, pixels: 1560 * 720) == text)
        precondition(render(custom, ram: 12 << 30, kit: nil, pixels: light) == extended)
        precondition(render(custom, pixels: 960 * 720 / 4) == extended)
        precondition(render(custom, pixels: 960 * 720 / 4 - 1) == nil)
        precondition(render(custom, pixels: 960 * 720 - 1) == extended)
        precondition(render(custom, pixels: 960 * 720) == nil)
        precondition(render(custom + "\u{0}", pixels: light) == nil)
        precondition(render(extended, pixels: light) == nil)
        precondition(render("", pixels: light) == nil)
        precondition(render("env.DXMT_WSI_MODE_TABLE = 0", pixels: light) == nil)
        precondition(render(custom, global: [modeKey: "0"], pixels: light) == nil)
        precondition(render(custom, tuned: [modeKey.lowercased()], pixels: light) == nil)
        precondition(render(custom, env: [mode: ""], pixels: light) == nil)
        precondition(render(custom, env: ["MADEIRA_ENV_LOCKED": "other, " + mode.lowercased()], pixels: light) == nil)
        precondition(render(custom + "\renv. " + mode + " =", pixels: light) == nil)
        precondition(render(stock, global: [modeKey: ""], pixels: light) == text)
        for (id, ea, install) in [(app, true, false), (app, false, true), (271590, false, false)] {
            let unchanged = DeckPartnerPlan.launchSettings(app: id, ea: ea, active: stock,
                                                           launcher: [], tuned: [], installing: install,
                                                           displayPixels: light)
            precondition(unchanged == nil)
        }

        let root = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
        let session = MadeiraConfig.gameURL!
        precondition(session.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"))
        let configs = session.deletingLastPathComponent().appendingPathComponent("GameConfigs")
        try FileManager.default.createDirectory(at: configs, withIntermediateDirectories: true)
        let profile = configs.appendingPathComponent("test.cfg")
        try Data(stock.utf8).write(to: profile)
        DeckFEXOptions.captureInheritedEnvironment()
        func prepare(_ pixels: Int? = nil) throws -> Bool {
            try DeckPartnerPlan.prepareSession(app: app, ea: false, launcher: [], tuned: [], installing: false,
                                               displayPixels: pixels)
        }
        for prefix in ["", "# BCD auto-tune, attempt 1\nsched-hints = 0\n", "# 中文\nother = 4\n"] {
            setenv("MADEIRA_CFG_GAME", profile.path, 1)
            _ = try MadeiraConfig.applyGame(prefix)
            let applied = try prepare()
            precondition(applied && String(cString: getenv("MADEIRA_CFG_GAME")) == session.path)
            for (key, value) in expected where Int64(value) != nil {
                precondition(madeira_cfg_int(key, -999) == Int64(value)!, key)
            }
            let saved = try Data(contentsOf: profile)
            precondition(saved == Data(stock.utf8))
            let again = try prepare()
            precondition(!again)
            for name in envKeys { setenv(name, "1", 1) }
            checkExit(MadeiraConfig.flag("MADEIRA_DOCK_END_AFTER_CLEAN_EXIT", fallback: false))
            DeckFEXOptions.restoreEnvironment()
            for name in envKeys { precondition(getenv(name) == nil) }
        }
        let global = MadeiraConfig.url!
        precondition(global.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"))
        try Data(custom.utf8).write(to: profile)
        setenv("MADEIRA_CFG_GAME", profile.path, 1)
        try Data(("env. " + mode + " =\n").utf8).write(to: global)
        let blocked = try prepare(light)
        precondition(!blocked)
        try FileManager.default.removeItem(at: global)
        let enabled = try prepare(light)
        let originalFile = try Data(contentsOf: profile)
        let temporary = try Data(contentsOf: session)
        precondition(enabled && originalFile == Data(custom.utf8) && temporary == Data(extended.utf8))
        precondition(madeira_cfg_int(modeKey, -1) == 1)
        setenv(mode, "1", 1)
        DeckFEXOptions.restoreEnvironment()
        precondition(getenv(mode) == nil)
        let full = "#" + String(repeating: "x", count: 65_535 - custom.utf8.count - 2) + "\n" + custom
        precondition(render(full, pixels: light) == nil)
        func testOverride(_ data: Data, prefix: String = "", allow: Bool = false) throws {
            try data.write(to: global)
            let input = Data((prefix + stock).utf8)
            try input.write(to: session)
            let applied = try prepare()
            let file = try Data(contentsOf: session)
            let after = try Data(contentsOf: global)
            precondition(applied == allow && after == data)
            precondition(file == (allow ? Data((prefix + text).utf8) : input))
        }
        for name in envKeys {
            let key = "env." + name
            for newline in ["\r", "\r\n", "\u{85}", "\u{0b}", "\u{0c}", "\u{2028}", "\u{2029}"] {
                let line = "# comment" + newline + key + "=0\n"
                try testOverride(Data(line.utf8))
                try testOverride(Data(), prefix: line)
            }
            for space in [" ", "\t", "\u{a0}"] {
                let line = "env." + space + name + "=\n"
                try testOverride(Data(line.utf8))
                try testOverride(Data(), prefix: line)
            }
            try testOverride(Data(key.utf8) + Data([0xa0, 61, 48]))
            try testOverride(Data([35, 0xe9, 10, 0xef, 0xbb, 0xbf]) + Data((key + "=0").utf8))
            try testOverride(Data(("# " + key + "=0\n" + key + "_OTHER=1").utf8), allow: true)
        }
        try testOverride(Data([35, 0xe9, 10]) + Data("# 备注\nother=1".utf8), allow: true)
        try testOverride(Data("swap-images = \n".utf8))
        try testOverride(Data([0]))
        try testOverride(Data(repeating: 35, count: 65_536))
        try FileManager.default.removeItem(at: global)
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: false)
        let unreadable = try prepare()
        precondition(!unreadable)
        try FileManager.default.removeItem(at: global)
        // Add one more byte to a launch file that exactly fits the C reader.
        for over in [0, 1] {
            let prefix = "#" + String(repeating: "x", count: 65_535 - text.utf8.count - 2 + over) + "\n"
            try Data((prefix + stock).utf8).write(to: session)
            let applied = try prepare()
            let result = try Data(contentsOf: session)
            precondition(applied == (over == 0))
            precondition(result == Data((prefix + (applied ? text : stock)).utf8))
        }
        print("PASS Steam RDR2 memory class, display modes, native settings, overrides and session cleanup")
    }
}
