// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
import Foundation

/// The Objective-C++ fixture uses the exact application cleanup implementation.
@_cdecl("gl_test_restore_fex_environment")
public func restoreFEXEnvironment() {
    DeckFEXOptions.restoreEnvironment()
}

@_cdecl("gl_test_game_overrides")
public func testGameOverrides(_ load: @convention(c) () -> Void) {
    let other = "GLADIOS_OTHER_FIXTURE"
    precondition(DeckLanguage.current.rawValue == CommandLine.arguments.last)
    let chinese = DeckLanguage.isChinese
    let keys = DeckFEXOptions.configurationKeys
    let profile = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String
    let separate = ["research-wow64-absolute", "research-scalar-mask", "research-integer"].contains(profile ?? "")
    let counts = ["research-scalar": 6, "research-scalar-rip": 7, "research-vector": 8,
                  "research-wow64-absolute": 7, "research-scalar-mask": 7, "research-integer": 10]
    precondition(DeckFEXOptions.tuningKeys.count == counts[profile ?? "", default: 0])
    precondition(keys.isSubset(of: DeckFEXOptions.tuningKeys))
    if separate {
        precondition(DeckFEXOptions.defaultKeys == ["env.GLADIOS_FEX_SCALAR"])
        var expected: Set<String> = ["env.GLADIOS_FEX_SCALAR", "env.GLADIOS_FEX_SIMD"]
        if profile == "research-scalar-mask" { expected.insert("env.GLADIOS_FEX_SCALAR_MASK") }
        precondition(keys == expected)
    } else {
        precondition(keys == DeckFEXOptions.defaultKeys)
    }
    let global = MadeiraConfig.url!
    let workingDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    precondition(global.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                 workingDirectory.resolvingSymlinksInPath().path)
    if !DeckFEXOptions.tuningKeys.isEmpty {
        let profileText = "# previous\renv.gladios_fex_simd = 1\n"
        let globalText = "env.GLADIOS_FEX_SCALAR = 0\n"
        let cfg = workingDirectory.appendingPathComponent("read-test.cfg")
        try! Data(globalText.utf8).write(to: global)
        try! Data(profileText.utf8).write(to: cfg)
        setenv("MADEIRA_CFG_GAME", cfg.path, 1)
        let id = UUID()
        DeckFEXOptions.trialReader.start(id) { env in
            env["GLADIOS_FEX_SCALAR"] == "0" && env["gladios_fex_simd"] == "1"
        }
        load()
        load()
        precondition(!DeckFEXOptions.trialReader.finish(UUID()))
        precondition(DeckFEXOptions.trialReader.finish(id))
        precondition(!DeckFEXOptions.trialReader.finish(id))
        try! FileManager.default.removeItem(at: cfg)
        try! FileManager.default.removeItem(at: global)
        unsetenv("MADEIRA_CFG_GAME")
        DeckFEXOptions.restoreEnvironment()
    }
    for key in DeckFEXOptions.defaultKeys {
        let name = String(key.dropFirst(4))
        let alias = name.lowercased()
        let entry = BCDConfigEntry(key: key, title: "", kind: .toggle, defaultValue: "1", category: "", note: "", choices: [])
        func row(_ value: String?) -> SettingRow {
            SettingRow(entry: entry, value: value) { precondition(MadeiraConfig.set(key, $0, fexKeys: keys)) }
        }
        precondition(row(nil).shownChoice == (chinese ? "默认尝试" : "Try by default"))
        precondition(row("1").shownChoice == (chinese ? "请求开启" : "Enable if supported"))
        precondition(row("0").shownChoice == (chinese ? "关闭" : "Off"))
        precondition(row("01").shownChoice.contains("01"))
        func failedExport() {
            load()
            for control in DeckFEXOptions.bundledDefaults {
                precondition(String(cString: getenv(control.name)) == "0")
            }
            unsetenv("MADEIRA_CFG_GAME")
            DeckFEXOptions.restoreEnvironment()
        }
        let writer = MadeiraConfig.gameURL!
        try? FileManager.default.removeItem(at: writer)
        try! FileManager.default.createDirectory(at: writer, withIntermediateDirectories: false)
        try! exportGame(key + " = 0\n", nil)
        failedExport()
        try! FileManager.default.removeItem(at: writer)
        for saved in [nil, key + " = 0\n"] {
            try! exportGame("plain = ok\n", saved, damage: true)
            failedExport()
        }
        try! exportGame("plain = ok", nil, damage: true, tuning: "layer = fixture")
        failedExport()
        func check(_ entry: String?, _ own: String?, _ expected: String?, unrelated: String? = nil,
                   desktop: Bool = false, tuning: String? = nil) {
            try! exportGame(entry, own, desktop: desktop, tuning: tuning)
            load()
            precondition(getenv(name).map { String(cString: $0) } == expected, "\(key), \(String(reflecting: entry)), \(String(reflecting: own))")
            precondition(getenv(other).map { String(cString: $0) } == unrelated)
            for sibling in DeckFEXOptions.defaultKeys where sibling != key {
                precondition(String(cString: getenv(String(sibling.dropFirst(4)))) == "1")
            }
            unsetenv(other)
            unsetenv("MADEIRA_CFG_GAME")
            DeckFEXOptions.restoreEnvironment()
            precondition(getenv(alias) == nil)
        }
        check(nil, nil, "1")
        // Exercise the real file-selection gates, including a profile or
        // tuning overlay that the LF-only parser would otherwise skip.
        func checkSIMD(_ entry: String?, _ saved: String?, globalValue: String, simd: String, scalar: String?,
                       desktop: Bool = false, tuning: String? = nil) {
            let bytes = Data("env.GLADIOS_FEX_SIMD = \(globalValue)\n".utf8)
            try! bytes.write(to: global)
            try! exportGame(entry, saved, desktop: desktop, tuning: tuning)
            load()
            precondition(getenv("GLADIOS_FEX_SIMD").map { String(cString: $0) } == simd, "Wrong SIMD override")
            precondition(getenv("GLADIOS_FEX_SCALAR").map { String(cString: $0) } == scalar, "Wrong scalar request")
            precondition((try! Data(contentsOf: global)) == bytes)
            try! FileManager.default.removeItem(at: global)
            unsetenv("MADEIRA_CFG_GAME")
            DeckFEXOptions.restoreEnvironment()
            precondition(getenv("GLADIOS_FEX_SIMD") == nil && getenv("GLADIOS_FEX_SCALAR") == nil)
        }
        if separate {
            // Already measured to fit. A late repair must not move any of
            // the original native settings past the reader's byte limit.
            let start = "env.GLADIOS_FEX_SIMD = 1\n#"
            let end = "\nsched-hints = 0\nrt-compress-ext = 0\n"
            let old = start + String(repeating: "x", count: 65535 - start.utf8.count - end.utf8.count) + end
            for launch in [nil, "", "# note"] {
                try! exportGame(launch, "env.GLADIOS_FEX_SIMD = 0\n", tuning: old)
                let selected = URL(fileURLWithPath: String(cString: getenv("MADEIRA_CFG_GAME")))
                let written = try! Data(contentsOf: selected)
                precondition(written.starts(with: old.utf8))
                load()
                precondition(getenv("GLADIOS_FEX_SIMD").map { String(cString: $0) } == "0")
                unsetenv("MADEIRA_CFG_GAME")
                DeckFEXOptions.restoreEnvironment()
            }
        }
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
            let head = "# note" + separator
            if profile == "research-scalar-mask" {
                // Requesting scalar can make a previously dormant mask take effect.
                // A game override must still take priority over the global value.
                let mask = "env.GLADIOS_FEX_SCALAR_MASK"
                let enabled = mask + " = 1\n"
                try! Data(enabled.utf8).write(to: global)
                for value in ["0", "", "1"] {
                    let saved = head + mask + " = " + value + "\n"
                    for overlay in [nil, enabled] {
                        try! exportGame(nil, saved, tuning: overlay)
                        load()
                        precondition(getenv("GLADIOS_FEX_SCALAR_MASK").map { String(cString: $0) } == value,
                                     "Wrong scalar-mask override")
                        precondition(getenv("GLADIOS_FEX_SCALAR").map { String(cString: $0) } == "1")
                        unsetenv("MADEIRA_CFG_GAME")
                        DeckFEXOptions.restoreEnvironment()
                        precondition(getenv("GLADIOS_FEX_SCALAR_MASK") == nil && getenv("GLADIOS_FEX_SCALAR") == nil)
                    }
                }
                try! FileManager.default.removeItem(at: global)
            }
            if separate {
                let on = head + "env.GLADIOS_FEX_SIMD = 1\n"
                let off = head + "env.GLADIOS_FEX_SIMD = 0\n"
                let both = head + "env.GLADIOS_FEX_SIMD = 0" + separator + "env.GLADIOS_FEX_SCALAR = 1\n"
                checkSIMD(nil, both, globalValue: "1", simd: "0", scalar: "1")
                checkSIMD(nil, on, globalValue: "0", simd: "1", scalar: nil)
                checkSIMD(nil, off, globalValue: "1", simd: "0", scalar: "1", desktop: true)
                checkSIMD(on, nil, globalValue: "0", simd: "1", scalar: nil)
                checkSIMD(off, on, globalValue: "0", simd: "1", scalar: nil, tuning: off)
                checkSIMD(on, both, globalValue: "1", simd: "0", scalar: "1", tuning: on)
                checkSIMD(nil, on, globalValue: "0", simd: "1", scalar: nil, desktop: true)
                checkSIMD(nil, on + key + " = 1\n", globalValue: "0", simd: "1", scalar: "1")
                try! Data(on.utf8).write(to: global)
                let option = "env.GLADIOS_FEX_SIMD"
                precondition(MadeiraConfig.all(fexKeys: keys)[option] == "1")
                precondition(MadeiraConfig.set(option, nil, fexKeys: keys))
                precondition(MadeiraConfig.all(fexKeys: keys)[option] == nil)
                try! FileManager.default.removeItem(at: global)
                check(nil, nil, "1")
            }
            let off = head + key + " = 0\n"
            let on = key + " = 1\n"
            let extra = "env." + other + " = keep\n"
            check(off, nil, "0")
            check(nil, off, "0")
            check(on, off, "0")
            check(on, off, "0", desktop: true)
            check(on, off, "0", tuning: "layer = fixture")
            check(nil, off, "0", tuning: on)
            check(off, on, "1")
            check(off, extra, "0", unrelated: "keep")
            check(extra, off, "0", unrelated: "keep")
            check(head + key + " = \n", nil, "")
            check(nil, head + key + " = 01\n", "01")
            check(head + "env. \t" + name + " = 1" + separator + key + " = 0\n", nil, "0")
            check(nil, head + "# " + key + " = 0\n", "1")
            check(head + "env." + alias + " = 0\n", nil, nil)
            check(nil, nil, "1")
            check(nil, head + "env." + alias + " = 1\n", nil)
            check(nil, nil, "1")
            check(head + "ENV." + name + " = 0\n", nil, "1")
            if separator != "\n" && separator != "\r\n" {
                let hidden = head + "env." + other + " = hidden" + separator
                check(hidden + key + " = 0\n", nil, "0")
                check(nil, hidden + key + " = 0\n", "0")
                check(hidden + "\n", nil, "1")
            }
            let prefix = Data(("\u{feff}# keep" + separator).utf8)
            let suffix = Data((separator + "# saved\n").utf8) + Data([35, 255, 10])
            let bytes = prefix + Data((key + " = ").utf8) + suffix
            try! bytes.write(to: global)
            let menu = row(MadeiraConfig.all(fexKeys: keys)[key])
            precondition(menu.explicitEmpty && menu.shownChoice == (chinese ? "已设空值（关闭）" : "Empty value (off)"))
            menu.choose("")
            precondition(MadeiraConfig.all(fexKeys: keys)[key] == nil)
            let cleaned = try! Data(contentsOf: global)
            let regular = separator == "\n" || separator == "\r\n"
            let remaining = regular ? Data(suffix.dropFirst(separator.utf8.count)) : suffix
            precondition(cleaned == prefix + remaining)
            try! bytes.write(to: global)
            let removed = try! MadeiraConfig.resetOverrides(keeping: [], fexKeys: keys)
            let reset = try! Data(contentsOf: global)
            precondition(removed == 1 && reset == cleaned)

            let neighbor = "env.GLADIOS_FEX_SIMD"
            let adjacent = neighbor + " = 1" + separator + key + " = 0\n"
            try! Data(adjacent.utf8).write(to: global)
            precondition(MadeiraConfig.set(neighbor, "0", fexKeys: keys))
            precondition(MadeiraConfig.all(fexKeys: keys)[key] == "0")
            load()
            precondition(String(cString: getenv(name)) == "0")
            DeckFEXOptions.restoreEnvironment()
            try! Data(on.utf8).write(to: global)
            let game = GameProfile(windowsPath: "fixture.exe")
            game.text = adjacent
            game.set(neighbor, "0")
            precondition(game.text.contains(key + " = 0"))
            check(nil, game.text, "0")

            try! exportGame(nil, "env.MADEIRA_SC_PA_POOLS = 1" + separator + key + " = 0\n")
            setenv("MADEIRA_DOCK_INSTALLS_SESSION", "1", 1)
            let filtered = Install.applyInstallSessionConfig()
            precondition(filtered.dropped == ["env.MADEIRA_SC_PA_POOLS"])
            DeckFEXOptions.skipDefaultsForLaunch()
            load()
            precondition(String(cString: getenv(name)) == "0")
            unsetenv("MADEIRA_DOCK_INSTALLS_SESSION")
            unsetenv("MADEIRA_CFG_GAME")
            DeckFEXOptions.restoreEnvironment()
            try! FileManager.default.removeItem(at: global)
        }

        // Editing one field must not switch a legacy line back to UTF-8,
        // making a formerly hidden paragraph separator take effect.
        let ambiguous = Data((key + " = ").utf8) + Data([0xff]) +
            Data(("\r# note\u{2029}env." + other + " = 1\n").utf8)
        try! ambiguous.write(to: global)
        precondition(!MadeiraConfig.set(key, nil, fexKeys: keys))
        do {
            _ = try MadeiraConfig.resetOverrides(keeping: [], fexKeys: keys)
            preconditionFailure("Unsafe legacy edit accepted")
        } catch {}
        let after = try! Data(contentsOf: global)
        precondition(after == ambiguous)
        try! FileManager.default.removeItem(at: global)
        let oldLine = Data([35, 255, 133]) + Data((key + " = 0\r" + key + " = 1\n").utf8)
        let oldFile = Data((key + " = 1\n").utf8) + oldLine + oldLine + Data((key + " = 0\n").utf8)
        try! oldFile.write(to: global)
        precondition(MadeiraConfig.set(key, nil, fexKeys: keys))
        let kept = try! Data(contentsOf: global)
        precondition(kept == Data([35, 255, 133, 13, 10, 35, 255, 133, 13, 10]))
        try! FileManager.default.removeItem(at: global)
        for _ in 0..<5 {
            precondition(MadeiraConfig.set(key, "0", fexKeys: keys))
            let content = try! Data(contentsOf: global)
            precondition(content == Data((key + " = 0\n").utf8))
        }
        try! FileManager.default.removeItem(at: global)
    }
}
