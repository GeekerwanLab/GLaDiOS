// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension SessionTrial {
    // This fixture uses only tune_session.sh's isolated application-support root.
    static func eaReturnReserveCases() throws {
        let activeURL = GameProfile(windowsPath: path).url!
        let globalURL = MadeiraConfig.url!
        let sessionURL = MadeiraConfig.gameURL!
        let root = GameProfile.directory!.standardizedFileURL
        let support = root.deletingLastPathComponent()
        precondition(globalURL.deletingLastPathComponent().standardizedFileURL.path == root.path)
        precondition(sessionURL.deletingLastPathComponent().standardizedFileURL.path == support.path)
        for url in [activeURL, globalURL, sessionURL] {
            precondition(!FileManager.default.fileExists(atPath: url.path))
        }
        let reserve = "MADEIRA_FEX_CALLRET_RESERVE_KB"
        let elide = "MADEIRA_FEX_CALLRET_ELIDE"
        let names = [reserve, elide]
        let lock = "MADEIRA_ENV_LOCKED"
        let variables = names + names.map { $0.lowercased() } + names.map { "WINE_HOST_" + $0 } +
                        [lock, "MADEIRA_CFG_GAME", "IDECK_EA_RENDERER", "MADEIRA_OPTIN_DLLS"]
        let inherited = variables.map { key in (key, getenv(key).map { String(cString: $0) }) }
        for key in variables { unsetenv(key) }
        defer {
            for (key, prior) in inherited {
                if let prior { setenv(key, prior, 1) } else { unsetenv(key) }
            }
            for url in [activeURL, globalURL, sessionURL] { try? FileManager.default.removeItem(at: url) }
        }
        let launcher = ["env.MADEIRA_SC_PA_POOLS = 2", "env.MADEIRA_EA_CEF = 1", "env.MADEIRA_ALIAS_RELEASE = 1"]
        let requested = "env." + reserve + " = 64\n"
        func result(_ text: String = "", tuned: Set<String> = [], original: () -> Bool = { true }) -> String {
            DeckPartnerPlan.launchSettings(app: 1262560, ea: true, active: text, launcher: launcher,
                                            tuned: tuned, installing: false, originalAllowsReserve: original)!
        }
        let baseline = result()
        precondition(baseline.components(separatedBy: requested).count == 2)
        let blocked = baseline.replacingOccurrences(of: requested, with: "")
        precondition(blocked.contains("env.MADEIRA_FEX_ARENA_REAP = 1\n"))
        precondition(blocked.contains("env.MADEIRA_NFS13_WINDOW = 1\n"))
        precondition(result(original: { false }) == blocked)
        for (app, ea, installing) in [(1282690, true, false), (1262560, false, false), (1262560, true, true)] {
            _ = DeckPartnerPlan.launchSettings(app: app, ea: ea, active: "", launcher: launcher,
                                              tuned: [], installing: installing, originalAllowsReserve: {
                preconditionFailure("An unrelated launch must not read the game file for the EA preset")
            })
        }
        precondition(!DeckPartnerPlan.allowEAReturnReserve(entry: nil, profileURL: nil))
        for data in [Data([0xff]), Data([0]), Data(repeating: 32, count: 65_536)] {
            try data.write(to: activeURL, options: .atomic)
            precondition(!DeckPartnerPlan.allowEAReturnReserve(entry: nil, profileURL: activeURL))
            let after = try Data(contentsOf: activeURL)
            precondition(after == data)
            try FileManager.default.removeItem(at: activeURL)
        }
        for name in names {
            let key = "env." + name
            for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
                for value in ["0", "512", "", "off", "01", "64"] {
                    let text = "# note" + separator + "env. \t" + name + " = " + value + "\n"
                    precondition(result(text) == text + blocked)
                    try Data(text.utf8).write(to: globalURL, options: .atomic)
                    precondition(result() == blocked)
                    let after = try Data(contentsOf: globalURL)
                    precondition(after == Data(text.utf8))
                    try FileManager.default.removeItem(at: globalURL)
                }
            }
            let old = Data([35, 255, 0x85]) + Data((key + " = 0\n").utf8)
            try old.write(to: globalURL, options: .atomic)
            precondition(result() == blocked)
            try FileManager.default.removeItem(at: globalURL)
            for text in [key + " = ", "ENV." + name.lowercased() + " = 0", "env." + name.lowercased() + " = 512",
                         "env." + lock + " = OTHER, " + name + ",SECOND", "env.WINE_HOST_" + name + " = 0"] {
                precondition(result(text) == text + blocked)
            }
            for text in ["# " + key + " = 0", key + "_OTHER = 1", "env." + lock + " = " + name + "_X"] {
                precondition(result(text) == text + baseline)
            }
            for inheritedName in [name, name.lowercased(), "WINE_HOST_" + name] {
                for value in ["", "0", "512"] {
                    setenv(inheritedName, value, 1)
                    precondition(result() == blocked)
                    unsetenv(inheritedName)
                }
            }
            precondition(result(tuned: [key]) == blocked)
            setenv(lock, "OTHER, " + name + " ,LAST", 1)
            precondition(result() == blocked)
            setenv(lock, name + "_OTHER", 1)
            precondition(result() == baseline)
            unsetenv(lock)
            let hidden = "# note\r" + key + " = 0\n"
            let locked = "# note\renv." + lock + " = OTHER, " + name + ",LAST\n"
            try Data(locked.utf8).write(to: globalURL, options: .atomic)
            precondition(result() == blocked)
            try FileManager.default.removeItem(at: globalURL)
            try Data(hidden.utf8).write(to: activeURL, options: .atomic)
            let original = { DeckPartnerPlan.allowEAReturnReserve(entry: nil, profileURL: activeURL) }
            precondition(result(original: original) == blocked)
            let written = try DeckPartnerPlan.prepareSession(app: 1262560, ea: true, launcher: launcher,
                                                            tuned: [], installing: false, originalAllowsReserve: original)
            let actual = try String(contentsOf: sessionURL, encoding: .utf8)
            let unchanged = try Data(contentsOf: activeURL)
            precondition(written && actual == blocked && unchanged == Data(hidden.utf8))
            unsetenv("MADEIRA_CFG_GAME")
            try FileManager.default.removeItem(at: activeURL)
            precondition(result(original: original) == baseline)
            precondition(!DeckPartnerPlan.allowEAReturnReserve(entry: hidden, profileURL: activeURL))
        }
        precondition(result() == baseline)
        print("PASS: EA return-stack requests respect explicit settings without changing other launcher lines")
    }

    /// Calibrate against the bytes the real writer emitted, including its
    /// filename and newline conventions. Vary only an inert comment after that.
    static func launchLimits() throws {
        try eaReturnReserveCases()
        let config = GameProfile(windowsPath: path).url!
        let base = config.deletingLastPathComponent().deletingLastPathComponent()
        precondition(MadeiraConfig.gameURL?.deletingLastPathComponent().standardizedFileURL.path
                     == base.standardizedFileURL.path, "test requires an isolated application support folder")
        let limit = Int(MADEIRA_CFG_MAX) - 1
        let observer = NotificationCenter.default.addObserver(forName: DeckPoolLayout.handoff,
                                                               object: nil, queue: nil) { note in
            (note.object as? NSMutableDictionary)?["default"] = true
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        typealias Launch = (String?, String, String, Bool, Int?)
        let cases: [Launch] = [
            (nil, "", "\n", false, nil),
            ("# 仅注释\r\n", "\u{FEFF}", "\r\n", true, nil),
            ("vram-mb = 3072", "", "", true, nil),
            ("\u{FEFF}vram-mb = 3072\r\n", "\u{FEFF}", "\r\n", false, nil),
            (nil, "", "\n", false, 2358720),
            ("bcd-fx-plan = 956,440,1434,660,2868,1320\nbcd-fx-backend = xess", "", "\n", true, 4115450),
            (nil, "", "\n", false, 447040),
            ("vram-mb = 3072", "", "\n", true, 1262560)
        ]
        // The standalone test binary has no bundled FEX profile. Exercise
        // the saved-file reader with explicit keys as a research build would.
        let overrides: [(Launch, String)] = [
            ((nil, "", "\n", false, nil), "env.GLADIOS_FEX_SIMD = 1\n"),
            (("# note", "", "\n", false, nil), "# note\renv.GLADIOS_FEX_SIMD = 0\renv.GLADIOS_FEX_SCALAR = 1\n"),
            (("vram-mb = 3072", "", "\n", true, 447040), "env.GLADIOS_FEX_SCALAR = 0\n")
        ]
        for ((launch, bom, ending, stack, app), fex) in cases.map({ ($0, "") }) + overrides {
            var record = entry
            record.gameConfigText = launch
            record.steamAppID = app
            var padding = 0
            for excess in [-1, 0, 1] {
                AutoTune.reset(path)
                let recommended = stack ? "swap-mb = 3072\r\n" : ""
                let text = bom + recommended + fex + "sched-hints = 0\r\n# 中文配置" + String(repeating: "x", count: padding)
                    + "\r\nrt-compress-ext = 0" + ending
                try Data(text.utf8).write(to: config)
                if stack { AutoTune.save(AutoTuneState(kept: ["swap-mb = 6144"]), path) }
                let baseline = try session(40, expects: [], record: record, profile: text)
                var state = try file.change(.toggle, expecting: baseline.revision)
                if stack {
                    for _ in 0..<2 { state = try session(46, expects: [.submission], record: record, profile: text) }
                    precondition(state.kept == [.submission])
                }
                let approved = try file.change(.select(state.next!), expecting: state.revision)
                setenv("MADEIRA_CFG_GAME", config.path, 1)
                AutoTune.exportLayer(for: record)
                let ea = app == 1262560
                DeckTuneLive.checkSteamLaunch(DeckTuneLive.preparationID, dockGame: app, ea: ea)
                let fits = excess <= 0
                AutoTune.sessionBegan(record, remember: true, dockWithoutEntry: false)
                let selected = URL(fileURLWithPath: String(cString: getenv("MADEIRA_CFG_GAME")))
                let applied = DeckPoolLayout.settings(launch, steamID: app, active: selected, global: nil, dockGame: app)
                let keys: Set<String> = fex.isEmpty ? [] : ["env.GLADIOS_FEX_SCALAR", "env.GLADIOS_FEX_SIMD"]
                let pairs = try MadeiraConfig.applyGame(applied, fexKeys: keys, onFailure: { preconditionFailure() }) {
                    selected.path == config.path ? nil : text
                }
                if let app {
                    _ = try DeckPartnerPlan.prepareSession(app: app, ea: ea, launcher: BCDLauncherSpec.eaApp.launcherOnlyConfig,
                                                           tuned: [], installing: false, originalAllowsReserve: {
                        DeckPartnerPlan.allowEAReturnReserve(entry: record.gameConfigText, profileURL: config)
                    })
                }
                let url = URL(fileURLWithPath: String(cString: getenv("MADEIRA_CFG_GAME")))
                let bytes = try Data(contentsOf: url).count
                let original = try Data(contentsOf: config)
                precondition(original == Data(text.utf8) && bytes <= limit)
                precondition(pairs["rt-compress-ext"] == "0" && madeira_cfg_int("rt-compress-ext", 1) == 0)
                precondition(pairs["sched-hints"] == "0" && madeira_cfg_int("sched-hints", 1) == 0)
                precondition((madeira_cfg_int("async-submit", 0) == 1) == fits)
                precondition((madeira_cfg_int("quiet-log", 0) == 1) == (stack && fits))
                precondition((madeira_cfg_int("swap-mb", 0) == 6144) == stack)
                if app == 2358720 { precondition(madeira_cfg_int("pool", 0) == 280) }
                if app == 4115450 { precondition(madeira_cfg_int("xess-psv", 0) == 1) }
                if app == 447040 { precondition(madeira_cfg_int("env.MADEIRA_SMC_HOT_PAGE", 0) == 64) }
                if ea { precondition(madeira_cfg_int("env.MADEIRA_NFS13_WINDOW", 0) == 1) }
                if launch?.contains("vram-mb") == true { precondition(madeira_cfg_int("vram-mb", 0) == 3072) }
                if excess < 0 { padding = limit - bytes }
                if excess == 0 { precondition(bytes == limit); padding += 1 }
                let active = try file.load()
                if fits {
                    precondition(AutoTune.deckRun?.trial == approved.next && active.inFlight == AutoTune.deckRun?.id)
                } else {
                    precondition(AutoTune.deckRun == nil && active == approved)
                }
                AutoTune.sessionEnded(AutoTuneSessionEnd(quitRequested: true, presents: 2400, seconds: 90))
                waitForAnalysis()
                let after = try file.load()
                if !fits { precondition(after == approved) }
            }
        }
        AutoTune.reset(path)
        print("PASS: native config at the byte limit and one over, standalone, merged, Steam pools and partner settings")
    }

    static func ordinaryChoiceAfterRestart(_ mode: String) throws {
        fexBuild = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String
        fexSeries = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String
        var launch = entry
        launch.reportNVIDIA = true
        if mode == "ordinary-seed" {
            try Data(own.utf8).write(to: GameProfile(windowsPath: path).url!)
            let first = try session(40, expects: [], record: launch)
            _ = try file.change(.toggle, expecting: first.revision)
            return
        }
        let previous = try file.load()
        let option: DeckTuneOption = previous.candidates.contains(.workers4) ? .workers4 : .quiet
        precondition(previous.next != option && previous.candidates.contains(option))
        let same = mode == "ordinary-same"
        let translator = DeckTuneLive.translatorIdentity
        let choices = previous.trialChoices(for: translator, fex: DeckTuneLive.fexChoices(entry))
        precondition(previous.needsBaseline(for: translator) == !same)
        precondition(choices.ordinary.contains(option) == same)
        if !same {
            let bytes = try Data(contentsOf: file.url)
            for action in [DeckTuneSearch.Action.select(option), .select(previous.next!), .skip] {
                do {
                    _ = try file.change(action, expecting: previous.revision)
                    preconditionFailure("An obsolete baseline accepted a new choice")
                } catch DeckTuneStore.Failure.changed {}
                precondition((try? Data(contentsOf: file.url)) == bytes)
            }
        }
        let measured = same ? previous : (try session(41, expects: [], record: launch))
        precondition(measured.approved == nil && measured.candidates.contains(option))
        let selected = try file.change(.select(option), expecting: measured.revision)
        precondition(selected.next == option && selected.approved == option)
        let run = DeckTuneLive.prepare(launch, state: AutoTune.state(path),
                                       blockedKeys: AutoTune.userKeys(launch))!.run
        precondition(run.trial == option)
        print("PASS: ordinary selection after a matching measurement")
    }

    static func researchRestart(_ mode: String) throws {
        if mode.hasPrefix("ordinary-") {
            try ordinaryChoiceAfterRestart(mode)
            return
        }
        if mode == "standard-choice" {
            try standardChoiceAfterRestart()
            return
        }
        precondition(DeckFEXOptions.tuningKeys.contains("env.GLADIOS_FEX_SIMD"))
        if mode == "seed" {
            try Data(own.utf8).write(to: GameProfile(windowsPath: path).url!)
            let baseline = try session(40, expects: [])
            _ = try file.change(.toggle, expecting: baseline.revision)
            let trial = try session(47, expects: [.submission])
            precondition(trial.confirmation?.option == .submission)
            return
        }
        let previous = try file.load()
        precondition(previous.confirmation?.option == .submission)
        let run = DeckTuneLive.prepare(entry, state: AutoTune.state(path), blockedKeys: AutoTune.userKeys(entry))!.run
        precondition((run.profile.fingerprint == previous.profile?.fingerprint) == (mode == "same"))
        precondition((run.trial == .submission) == (mode == "same"))
        precondition((try? file.load()) == previous)
    }

    // Two real processes share a record. Only the translator profile changes.
    static func standardChoiceAfterRestart() throws {
        fexBuild = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXProfile") as? String
        fexSeries = Bundle.main.object(forInfoDictionaryKey: "GLaDiOSFEXSeries") as? String
        precondition(fexSeries == DeckTuneFEX.reviewedSeries)
        if fexBuild == "standard-apple-m1" {
            try Data(own.utf8).write(to: GameProfile(windowsPath: path).url!)
            let first = try session(40, expects: [])
            _ = try file.change(.toggle, expecting: first.revision)
            return
        }
        precondition(fexBuild == "standard")
        let previous = try file.load()
        let current = DeckTuneLive.fexChoices(entry)!
        let fresh = DeckTuneLive.prepare(entry, state: AutoTune.state(path),
                                         blockedKeys: AutoTune.userKeys(entry))!.run.profile
        precondition(previous.canSelectFEX && previous.profile?.bits == current.bits)
        precondition(previous.profile?.fingerprint != fresh.fingerprint)
        precondition(current.snapshot.original == fresh.fingerprint && current.available.contains(.scalar))
        let offered = previous.trialChoices(fex: current)
        precondition(previous.needsBaseline(for: current.translatorIdentity))
        precondition(offered.manual == nil && offered.ordinary.isEmpty)
        var selection = previous
        selection.change(.startFEX(.scalar, current))
        precondition(selection == previous && !selection.hold)
        precondition((try? file.load()) == previous)

        // The stored entry and its actual launch can legitimately differ.
        // NGX applies a transient NVIDIA override that repeats on each launch.
        var launch = entry
        launch.reportNVIDIA = true
        let measured = try session(41, expects: [], record: launch)
        let panel = DeckTuneLive.fexChoices(entry)!
        precondition(measured.profile?.fingerprint != panel.snapshot.original)
        precondition(measured.trialChoices(fex: panel).manual?.available.contains(.scalar) == true)
        let saved = try file.change(.startFEX(.scalar, panel), expecting: measured.revision)
        precondition(saved.fex != nil && saved.hold)
        let prepared = DeckTuneLive.prepare(launch, state: AutoTune.state(path),
                                            blockedKeys: AutoTune.userKeys(launch))!
        precondition(prepared.run.fex?.stage == .baseline && prepared.run.lines.isEmpty)
        print("PASS: stale translator choices rejected, matching launch overrides preserved")
    }

    static func changedResearchInputs() throws {
        let game = GameProfile(windowsPath: path).url!
        let global = MadeiraConfig.url!
        // A noncanonical environment spelling can suppress an automatic
        // request between two sessions even when no menu row shows it.
        let aliases = ["gladios_fex_simd", "GlAdIoS_Fex_Simd", "gladios_fex_scalar"]
        let options = aliases + ["GLADIOS_FEX_SIMD", "GLADIOS_FEX_NARROW_COMPARE"]
        for separator in ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"] {
            AutoTune.reset(path)
            let empty = Data("# note\n".utf8)
            try empty.write(to: global)
            let base = try session(40, expects: [])
            _ = try file.change(.toggle, expecting: base.revision)
            let previous = try session(47, expects: [.submission])
            precondition(previous.confirmation?.option == .submission)
            for name in options {
                for value in ["1", "0", ""] {
                    let data = Data(("# note" + separator + "env." + name + " = " + value + "\n").utf8)
                    try data.write(to: global)
                    let prepared = DeckTuneLive.prepare(entry, state: AutoTune.state(path),
                                                        blockedKeys: AutoTune.userKeys(entry))
                    precondition(prepared != nil && prepared?.run.trial == nil)
                    precondition(prepared?.run.profile.fingerprint != previous.profile?.fingerprint)
                    precondition((try? Data(contentsOf: global)) == data)
                }
            }
            try empty.write(to: global)
            let confirmed = try session(52, expects: [.submission])
            precondition(confirmed.kept == [.submission])
            try FileManager.default.removeItem(at: global)
        }
        AutoTune.reset(path)
        print("PASS: research aliases and optional folds invalidate stale confirmation measurements")
        let change = Data("# late\renv.GLADIOS_FEX_SIMD = 1\n".utf8)
        let baseline = try session(40, expects: [])
        _ = try file.change(.toggle, expecting: baseline.revision)
        let pending = try session(46, expects: [.submission])
        precondition(pending.confirmation?.option == .submission)
        for read in [ResearchRead.missing, .globalEdit, .gameEdit, .changedThenRestored] {
            let state = try session(52, expects: [.submission], read: read)
            precondition(state.inFlight == nil && state.history == pending.history)
            precondition(state.confirmation == pending.confirmation && state.kept.isEmpty)
        }
        print("PASS: failed reads and transient Wine settings invalidate successful measurements")
        for url in [game, global] {
            let original = try? Data(contentsOf: url)
            let edited = (original ?? Data()) + change
            let state = try session(50, expects: [.submission]) {
                try edited.write(to: url)
            }
            precondition(state.inFlight == nil && state.history == pending.history)
            precondition(state.confirmation == pending.confirmation && state.kept.isEmpty)
            precondition((try? Data(contentsOf: url)) == edited)
            if let original { try original.write(to: url) }
            else { try FileManager.default.removeItem(at: url) }
        }
        let accepted = try session(50, expects: [.submission])
        precondition(accepted.kept == [.submission])
        let rejected = try session(54, expects: [.submission, .quiet], rejected: true) {
            try (Data(own.utf8) + change).write(to: game)
        }
        precondition(rejected.kept == [.submission] && rejected.latest?.result == .rejected)
        try Data(own.utf8).write(to: game)
        AutoTune.reset(path)
        print("PASS: late edits block stale research scores without masking a player veto")
    }

    static func preflight() throws {
        let base = try session(40, expects: [])
        _ = try file.change(.toggle, expecting: base.revision)
        _ = try session(46, expects: [.submission])
        let win = try session(46, expects: [.submission])
        defaults.setVolatileDomain([AutoTune.globalKey: true, AutoTuneAsk.key: true], forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain([AutoTune.globalKey: true, AutoTuneAsk.key: false], forName: UserDefaults.argumentDomain)
        }
        let approved = try file.change(.select(.quiet), expecting: win.revision)
        precondition(approved.kept == [.submission] && approved.approved == .quiet)
        let config = GameProfile(windowsPath: path).url!
        let launch = AutoTune.launchURL!
        func prepare() -> UUID {
            setenv("MADEIRA_CFG_GAME", config.path, 1)
            let layer = AutoTune.exportLayer(for: entry)
            precondition(layer["quiet-log"] == "1" && layer["async-submit"] == "1")
            return DeckTuneLive.preparationID!
        }
        // Retry even when the cancelled preflight never calls back.
        let old = prepare()
        let current = prepare()
        DeckTuneLive.cancelPreparation(path: path, id: old)
        DeckTuneLive.cancelPreparation(path: path + ".other", id: current)
        precondition(DeckTuneLive.preparationID == current && madeira_cfg_int("quiet-log", 0) == 1)
        DeckTuneLive.cancelPreparation(path: path, id: current)
        precondition(DeckTuneLive.preparationID == nil && madeira_cfg_int("quiet-log", 0) == 0)
        let unchanged = try file.load()
        precondition(unchanged == approved && !AutoTune.analysisPending(path))

        func finishWithoutTrial() {
            AutoTune.sessionBegan(entry, remember: true, dockWithoutEntry: false)
            precondition(AutoTune.deckRun == nil && madeira_cfg_int("async-submit", 0) == 0)
            precondition(madeira_cfg_int("sched-hints", 1) == 0)
            AutoTune.sessionEnded(AutoTuneSessionEnd(quitRequested: true, presents: 2400, seconds: 90))
            waitForAnalysis()
        }
        if DeckFEXOptions.configurationKeys.contains("env.GLADIOS_FEX_SIMD") {
            let original = try Data(contentsOf: config)
            for line in ["env.GLADIOS_FEX_SIMD = 1", "env.GLADIOS_FEX_SCALAR = ",
                         "env.gladios_fex_simd = 1", "env.GLADIOS_FEX_NARROW_COMPARE = 1"] {
                _ = prepare()
                try (original + Data(("\n# note\r" + line + "\n").utf8)).write(to: config)
                finishWithoutTrial()
                try original.write(to: config)
                let preserved = try file.load()
                precondition(preserved == approved)
            }
            print("PASS: late research profile changes cancel the pending performance overlay")
        }
        let install = prepare()
        DeckTuneLive.checkSteamLaunch(install, dockGame: 1262560, installing: true)
        finishWithoutTrial()
        let skipped = try file.load()
        precondition(skipped == approved)

        // An unwritable temporary launch file must not arm a ticket.
        try FileManager.default.removeItem(at: launch)
        try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: false)
        setenv("MADEIRA_CFG_GAME", config.path, 1)
        precondition(AutoTune.exportLayer(for: entry).isEmpty)
        precondition(DeckTuneLive.preparationID == nil && madeira_cfg_int("sched-hints", 1) == 0)
        finishWithoutTrial()
        try FileManager.default.removeItem(at: launch)
        _ = prepare()
        try FileManager.default.removeItem(at: launch)
        finishWithoutTrial()
        _ = prepare()
        try Data("async-submit = 1\n".utf8).write(to: launch, options: .atomic)
        finishWithoutTrial()
        let failed = try file.load()
        precondition(failed == approved)

        // An edit while Dock is waiting must win at handoff, including the
        // native settings actually used by the game.
        _ = prepare()
        let changed = try file.change(.toggle, expecting: approved.revision)
        finishWithoutTrial()
        let result = try file.load()
        precondition(result == changed)
        AutoTune.reset(path)
        print("PASS: preflight cancellation, stale callbacks, write failure and concurrent edits")
    }
}
