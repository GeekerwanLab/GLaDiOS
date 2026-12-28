// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension SessionTrial {
    static var fexBuild: String?
    static var fexSeries: String?

    // A fresh host process simulates launch defaults before any Wine session.
    static func inheritedFEX() throws {
        let supplied = [
            "GLADIOS_FEX_SCALAR": "0", "GLADIOS_FEX_SIMD": "", "GLADIOS_FEX_BITFIELDS": "01",
            "GLADIOS_FEX_LEA": "1", "gladios_fex_Lea": "+0", "gLaDios_fex_setcc": "false",
            "GLADIOS_FEX_BRANCH_MOVES_EXTRA": "1", "GLADIOS_FEX_RIP_LOADS": "0",
            "GLADIOS_FEX_MOVMSKPS": "1", "GLADIOS_FEX_BLEND_MASK": "", "GLADIOS_FEX_WOW64_ABSOLUTE_LOADS": "01",
            "GLADIOS_FEX_SCALAR_MASK": "1", "GLADIOS_FEX_NARROW_COMPARE": "", "GLADIOS_FEX_MOVZX_SHR": "01",
            "GLADIOS_FEX_SHIFT_ALU": "0", "GLADIOS_FEX_PRODUCT_ALU": "1"
        ]
        for (name, value) in supplied { setenv(name, value, 1) }
        DeckFEXOptions.captureInheritedEnvironment()
        fexBuild = "standard"
        fexSeries = DeckTuneFEX.reviewedSeries
        let standard: Set<String> = [
            "env.GLADIOS_FEX_SCALAR", "env.GLADIOS_FEX_SIMD", "env.GLADIOS_FEX_BITFIELDS",
            "env.GLADIOS_FEX_LEA", "env.GLADIOS_FEX_BRANCH_MOVES", "env.GLADIOS_FEX_SETCC"
        ]
        let manual = Set(DeckTuneFEX.allCases.map(\.key))
        precondition(manual == standard && standard.isSubset(of: DeckFEXOptions.keys))
        let research = DeckFEXOptions.keys.subtracting(standard)
        precondition(manual.isDisjoint(with: research))
        let available = DeckTuneLive.fexChoices(entry)!
        for key in research {
            precondition(available.snapshot.settings[key] == nil)
            var unrelated = entry
            unrelated.gameConfigText = key + " = invalid"
            let unknown = DeckTuneLive.fexChoices(unrelated)!
            precondition(unknown.available == available.available && unknown.snapshot.settings == available.snapshot.settings)
        }
        precondition(available.available == [.branchMoves] && available.snapshot.settings[DeckTuneFEX.lea.key] == .on)
        var wow = entry
        wow.bits = 32
        precondition(DeckTuneLive.fexChoices(wow)?.available.isEmpty == true)

        // A completed or failed launch may have exported every switch. Neither
        // residue nor cleanup should change what the UI offers on a retry.
        for control in DeckFEXOptions.controls { setenv(control.name, "1", 1) }
        unsetenv("gladios_fex_Lea")
        setenv("gLaDios_fex_setcc", "1", 1)
        setenv("gladios_fex_BRANCH_MOVES", "0", 1)
        setenv("gladios_fex_branch_moves_extra", "keep", 1)
        DeckFEXOptions.captureInheritedEnvironment()
        precondition(DeckTuneLive.fexChoices(entry) == available)
        DeckFEXOptions.restoreEnvironment()
        precondition(DeckTuneLive.fexChoices(entry) == available)
        for (name, value) in supplied { precondition(String(cString: getenv(name)) == value) }
        precondition(getenv("gladios_fex_BRANCH_MOVES") == nil)
        precondition(String(cString: getenv("gladios_fex_branch_moves_extra")) == "keep")
        unsetenv("gladios_fex_branch_moves_extra")
        precondition(getenv("GLADIOS_FEX_BRANCH_MOVES") == nil && getenv("GLADIOS_FEX_SETCC") == nil)

        // A trial approved before the launcher took control must be blocked at
        // export as well as in the UI. A free key still works in this process.
        try Data(own.utf8).write(to: GameProfile(windowsPath: path).url!)
        let base = try session(40, expects: [])
        let enabled = try file.change(.toggle, expecting: base.revision)
        let old = DeckTuneFEX.Context(build: fexBuild, series: fexSeries, bits: 64, keys: [])!
        for option in DeckTuneFEX.allCases {
            var saved = enabled
            saved.change(.startFEX(option, option == .branchMoves ? available : old))
            saved.fex?.baseline = base.baseline
            saved.fex?.activeSiblings = []
            saved.change(.approveFEX(saved.fex!.descriptor))
            precondition(saved.fex?.approved == true)
            try JSONEncoder().encode(saved).write(to: file.url, options: .atomic)
            let run = DeckTuneLive.prepare(entry, state: AutoTune.state(path), blockedKeys: [])!.run
            let free = option == .branchMoves
            precondition(run.lines == (free ? [option.line] : []))
            precondition((run.blocked == nil) == free)
        }
        print("PASS: inherited FEX settings, explicit zero, empty, aliases, cleanup and stale approvals")
    }

    static func fexExperiments() throws {
        let series = DeckTuneFEX.reviewedSeries
        defer { fexBuild = nil; fexSeries = nil; AutoTune.reset(path) }
        precondition(DeckTuneLive.fexChoices(entry) == nil)
        fexBuild = "standard"
        precondition(DeckTuneLive.fexChoices(entry) == nil)
        fexSeries = String(repeating: "a", count: 64)
        precondition(DeckTuneLive.fexChoices(entry) == nil)
        fexSeries = series
        for profile in ["experimental", "standard-apple-m1", "research-scalar", "research-scalar-rip",
                        "research-vector", "research-wow64-absolute", "research-scalar-mask", "research-integer"] {
            fexBuild = profile
            precondition(DeckTuneLive.fexChoices(entry) == nil)
            // Even a matching standard digest cannot authorize a different build.
            func unexpectedSnapshot() -> DeckTuneFEX.Snapshot? { preconditionFailure("Read research settings") }
            precondition(DeckTuneFEX.Context(build: profile, series: series, bits: 64, keys: [], snapshot: unexpectedSnapshot()) == nil)
        }
        fexBuild = "standard"

        let global = MadeiraConfig.url!
        precondition(global.deletingLastPathComponent().standardizedFileURL.path ==
                     GameProfile.directory!.standardizedFileURL.path && !MadeiraConfig.present)
        try Data("\u{FEFF}env.GLADIOS_FEX_SIMD = 1\r\nenv.GLADIOS_FEX_SIMD = 0\r\n".utf8).write(to: global)
        precondition(DeckTuneLive.fexChoices(entry)?.available.contains(.simd) == false)
        try Data("# line\renv. GLADIOS_FEX_SIMD =\r# env.GLADIOS_FEX_SETCC = 1".utf8).write(to: global)
        let config = GameProfile(windowsPath: path).url!
        try Data((own + "env.\tGLADIOS_FEX_LEA = +0\r").utf8).write(to: config)
        var special = entry
        special.gameConfigText = "# entry\u{2028}ENV.gladios_fex_scalar = false"
        precondition(DeckTuneLive.fexChoices(special)?.available == [.bitfields, .branchMoves, .setCC])
        try Data(own.utf8).write(to: config)
        try FileManager.default.removeItem(at: global)
        AutoTune.save(AutoTuneState(kept: ["env.GLADIOS_FEX_LEA = 0"]), path)
        precondition(DeckTuneLive.fexChoices(entry)?.available.contains(.lea) == false)
        AutoTune.reset(path)
        let start = try session(40, expects: [])
        _ = try file.change(.toggle, expecting: start.revision)
        _ = try session(46, expects: [.submission])
        let before = try session(47, expects: [.submission])
        try researchTransitions(before)
        try siblingChanges(before)
        let context = DeckTuneLive.fexChoices(entry)!
        precondition(context.available == DeckTuneFEX.allCases)
        var edited = entry
        edited.gameConfigText = "env.GLADIOS_FEX_SCALAR = 0"
        precondition(DeckTuneLive.fexChoices(edited)?.available == DeckTuneFEX.allCases.filter { $0 != .scalar })
        _ = try file.change(.startFEX(.scalar, context), expecting: before.revision)
        let branch = "GLaDiOS: branch moves=false setcc=false\n"
        let off = branch + "GLaDiOS: scalar fold=false bitfields=false simd=false lea=false"
        let on = branch + "GLaDiOS: scalar fold=true bitfields=false simd=false lea=false"
        let probe = "FEX: ml1231 iOS ARM64EC host features: LRCPC2=1 AFP=0 (probe AFP=1,FLAGM=1)"
        func play(_ stage: DeckTuneFEX.Stage, _ fps: Int, _ receipt: String) throws -> DeckTuneSearch {
            try session(fps, expects: [.submission],
                        fex: .init(option: .scalar, stage: stage, series: series), module: receipt)
        }
        let reference = try play(.baseline, 45, off + "\n" + probe)
        precondition(reference.fex?.baseline?.fps == 45 && reference.next == nil && reference.hold)
        _ = try file.change(.approveFEX(reference.fex!.descriptor), expecting: reference.revision)
        let first = try play(.trial, 49, on)
        precondition(first.latest?.result == .pending && first.fex?.approved == false)
        precondition(first.history == before.history && first.wins == before.wins)
        let waiting = try session(50, expects: [.submission])
        precondition(waiting.fex?.first?.fps == 49 && waiting.fex?.approved == false)
        _ = try file.change(.approveFEX(waiting.fex!.descriptor), expecting: waiting.revision)
        let done = try play(.confirmation, 51, on)
        precondition(done.latest?.result == .accepted && done.fex?.winner?.fps == 51)
        precondition(done.latest?.reference?.fps == 45 && done.wins == before.wins)
        let active = try play(.retained, 51, on)
        precondition(active.latest?.result == .retained)
        let reverted = try play(.retained, 56, on + "\n" + off)
        precondition(reverted.latest?.result == .skipped && reverted.fex == nil)
        precondition(reverted.hold && reverted.wins == before.wins && reverted.reference == before.reference)
        precondition(reverted.tried == before.tried && !reverted.report(ask: false).contains(series))
        try receiptBoundaries()
        siblingReceipts()
        checkAppleFeaturesStack()
        try editedDuringHandoff(context, state: reverted, receipt: off + "\n" + probe)
        print("PASS: standard-only manual FEX, fresh control, explicit retry, kept wins and receipt conflict")
    }

    // Keep the build identity fixed in this host fixture. Switching the FEX
    // profile alone must invalidate an approval, not replay it on another kit.
    // A real change to the global configuration has its own baseline rules.
    static func researchTransitions(_ initial: DeckTuneSearch) throws {
        let saved = try Data(contentsOf: file.url)
        let global = MadeiraConfig.url!
        let originalBuild = fexBuild, originalSeries = fexSeries
        let manual = Set(DeckTuneFEX.allCases.map(\.key))
        let names = DeckFEXOptions.controls.map(\.name).filter { !manual.contains("env." + $0) }
        DeckFEXOptions.captureInheritedEnvironment()
        DeckFEXOptions.restoreEnvironment()
        let initialEnvironment = names.map { DeckFEXOptions.inheritedSetting($0) }
        defer {
            fexBuild = originalBuild
            fexSeries = originalSeries
            DeckFEXOptions.restoreEnvironment()
            try? FileManager.default.removeItem(at: global)
            try! saved.write(to: file.url, options: .atomic)
        }
        precondition(!MadeiraConfig.present && !initial.wins.isEmpty)
        for profile in ["standard-apple-m1", "research-vector", "research-wow64-absolute", "research-scalar-mask", "research-integer"] {
            for approved in [false, true] {
                fexBuild = originalBuild
                fexSeries = originalSeries
                var state = initial
                if approved {
                    state.change(.startFEX(.scalar, DeckTuneLive.fexChoices(entry)!))
                    state.fex?.baseline = initial.reference
                    state.fex?.activeSiblings = []
                    state.change(.approveFEX(state.fex!.descriptor))
                    precondition(state.fex?.approved == true && state.fex?.stage == .trial)
                } else if !state.hold {
                    state.change(.hold)
                }
                precondition(state.hold)
                try JSONEncoder().encode(state).write(to: file.url, options: .atomic)
                fexBuild = profile
                fexSeries = profile == "standard-apple-m1" ? originalSeries : String(repeating: "b", count: 64)
                precondition(DeckTuneLive.fexChoices(entry) == nil)
                let first = try session(48, expects: approved ? [] : [.submission])
                precondition(first.fex == nil && first.hold && first.wins == initial.wins)
                precondition(first.reference == initial.reference && first.tried == initial.tried)
                precondition(first.latest?.result == (approved ? .skipped : .retained))
                let receipt = try String(contentsOf: LogStore.shared.logFileURL, encoding: .utf8)
                precondition(!receipt.contains("GLADIOS_FEX_") && !receipt.contains("GLaDiOS: scalar fold="))
                for name in names { setenv(name, "1", 1) }
                DeckFEXOptions.restoreEnvironment()
                for (i, name) in names.enumerated() {
                    let actual = getenv(name).map { String(cString: $0) }
                    let prior = initialEnvironment[i]
                    if prior != "?" { precondition(actual == prior) }
                }
                fexBuild = originalBuild
                fexSeries = originalSeries
                let restored = try session(48, expects: [.submission])
                precondition(restored.fex == nil && restored.hold && restored.wins == initial.wins)
                precondition(restored.tried == initial.tried && restored.reference == initial.reference)
            }
        }
        // Editing even an invisible research key is a real configuration
        // change and must not be mistaken for an unchanged background.
        try saved.write(to: file.url, options: .atomic)
        let before = DeckTuneLive.fexChoices(entry)!
        try Data("env.GLADIOS_FEX_WOW64_ABSOLUTE_LOADS = 1\n".utf8).write(to: global, options: .atomic)
        let edited = DeckTuneLive.fexChoices(entry)!
        precondition(before.available == edited.available && before.snapshot.settings == edited.snapshot.settings)
        precondition(before.snapshot.background != edited.snapshot.background)
        let fresh = try session(42, expects: [])
        precondition(fresh.fex == nil && fresh.wins.isEmpty && fresh.latest?.result == .baseline)
    }


    static func siblingChanges(_ initial: DeckTuneSearch) throws {
        let global = MadeiraConfig.url!
        let config = GameProfile(windowsPath: path).url!
        let prior = try Data(contentsOf: file.url)
        let auto = AutoTune.state(path)
        let allStages: [DeckTuneFEX.Stage] = [.baseline, .trial, .confirmation, .retained]
        let fast = DeckTuneSample(source: .session, seconds: 60, frames: 3120, p99: 22, worst: 120,
                                  stalls: 0, stallSeconds: 0, generated: 0, cap: 60, thermal: 0, lowPower: false)
        func save(_ stage: DeckTuneFEX.Stage, _ record: LibraryEntry = entry) throws {
            let context = DeckTuneLive.fexChoices(record)!
            var state = initial
            var profile = DeckTuneLive.prepare(record, state: auto, blockedKeys: AutoTune.userKeys(record))!.run.profile
            profile.observedDX12 = true
            state.profile = profile
            state.change(.startFEX(.scalar, context))
            if stage != .baseline {
                state.fex?.baseline = initial.reference
                state.fex?.activeSiblings = []
            }
            if stage == .confirmation || stage == .retained { state.fex?.first = fast }
            if stage == .retained { state.fex?.winner = fast }
            if stage.isTest { state.change(.approveFEX(state.fex!.descriptor)) }
            precondition(state.fex?.request?.stage == stage)
            try JSONEncoder().encode(state).write(to: file.url, options: .atomic)
        }
        func cancelled() throws {
            let updated = try file.load()
            precondition(updated.fex == nil && updated.hold && updated.wins == initial.wins)
            precondition(updated.tried == initial.tried && updated.reference == initial.reference)
        }
        let breaks = ["\n", "\r\n", "\r", "\u{b}", "\u{c}", "\u{85}", "\u{2028}", "\u{2029}"]
        let edits: [(String?, String?)] = [(nil, "1"), ("0", "1"), ("1", "0"), ("0", ""),
                                           ("0", nil), ("0", "+0"), ("0", "0")]
        for sep in breaks {
            for sibling in DeckTuneFEX.allCases where sibling != .scalar {
                func change(_ value: String?) throws {
                    let key = String(sibling.key.dropFirst(4))
                    let text = "# options" + sep + (value.map { "env. \t" + key + " = " + $0 + "\n" } ?? "")
                    try Data(text.utf8).write(to: global, options: .atomic)
                }
                for (old, new) in edits {
                    try change(old)
                    try save(.trial)
                    try change(new)
                    let plan = DeckTuneLive.prepare(entry, state: auto, blockedKeys: AutoTune.userKeys(entry))!
                    if old == new {
                        precondition(plan.run.fex?.stage == .trial)
                    } else {
                        precondition(plan.run.fex == nil && plan.run.lines.isEmpty)
                        _ = try plan.begin()
                        try cancelled()
                    }
                }
            }
        }
        let sibling = DeckTuneFEX.simd
        let changed = "# test\r" + sibling.line + "\n"
        // A hidden config change previously let a 45, 49, 51 FPS sequence
        // keep a combined result as if only the selected switch had changed.
        try FileManager.default.removeItem(at: global)
        try save(.trial)
        try Data(changed.utf8).write(to: global)
        let skipped = try session(49, expects: [])
        precondition(skipped.latest?.result == .skipped && skipped.fex == nil)
        let after = try session(51, expects: [.submission])
        precondition(after.fex == nil && after.wins == initial.wins && after.hold)
        try FileManager.default.removeItem(at: global)

        for stage in allStages {
            for source in ["global", "entry", "game", "repair"] {
                try save(stage)
                var current = entry
                let launch = AutoTune.exportLayer(for: entry)
                precondition(launch[DeckTuneFEX.scalar.key] == (stage == .baseline ? nil : "1"))
                switch source {
                case "global": try Data(changed.utf8).write(to: global)
                case "entry": current.gameConfigText = changed
                case "game": try Data((own + changed).utf8).write(to: config, options: .atomic)
                default: AutoTune.save(AutoTuneState(kept: [sibling.line]), path)
                }
                precondition(DeckTuneLive.begin(current, allow: true) == nil)
                try cancelled()
                if let live = getenv("MADEIRA_CFG_GAME") {
                    let text = try String(contentsOfFile: String(cString: live), encoding: .utf8)
                    precondition(MadeiraConfig.parse(text)[DeckTuneFEX.scalar.key] == nil)
                }
                if MadeiraConfig.present { try FileManager.default.removeItem(at: global) }
                try Data(own.utf8).write(to: config)
                AutoTune.save(auto, path)
                unsetenv("MADEIRA_CFG_GAME")
            }
        }
        // Last value wins within a source. A user assignment supersedes a
        // compatibility suggestion, and the game's own file wins over both.
        let off = sibling.key + " = 0"
        try Data((sibling.line + "\r" + off).utf8).write(to: global)
        var live = entry
        precondition(DeckTuneLive.fexChoices(live)?.snapshot.settings[sibling.key] == .off)
        live.gameConfigText = sibling.line
        AutoTune.save(AutoTuneState(kept: [off]), path)
        precondition(DeckTuneLive.fexChoices(live)?.snapshot.settings[sibling.key] == .on)
        try Data((own + off).utf8).write(to: config)
        precondition(DeckTuneLive.fexChoices(live)?.snapshot.settings[sibling.key] == .off)
        try Data(own.utf8).write(to: config)
        try FileManager.default.removeItem(at: global)
        AutoTune.save(auto, path)
        try prior.write(to: file.url, options: .atomic)
        print("PASS: FEX sibling values, native separators, launch order, four stages and handoff withdrawal")
    }

    static func editedDuringHandoff(_ context: DeckTuneFEX.Context, state: DeckTuneSearch,
                                    receipt: String) throws {
        _ = try file.change(.startFEX(.scalar, context), expecting: state.revision)
        let baseline = try session(45, expects: [.submission],
                                   fex: .init(option: .scalar, stage: .baseline, series: context.series), module: receipt)
        let approved = try file.change(.approveFEX(baseline.fex!.descriptor), expecting: baseline.revision)
        let config = GameProfile(windowsPath: path).url!
        let fallback = own + "env.GLADIOS_FEX_SCALAR = 0\r\n"
        let prepared = AutoTune.exportLayer(for: entry)
        precondition(prepared[DeckTuneFEX.scalar.key] == "1")
        try Data(fallback.utf8).write(to: config, options: .atomic)
        AutoTune.sessionBegan(entry, remember: true, dockWithoutEntry: false)
        precondition(AutoTune.deckRun == nil)
        let active = String(cString: getenv("MADEIRA_CFG_GAME"))
        precondition(active == config.path)
        let original = try Data(contentsOf: config)
        let latest = try file.load()
        precondition(original == Data(fallback.utf8) && latest.fex == nil && latest.hold)
        precondition(latest.wins == approved.wins && latest.reference == approved.reference)
        AutoTune.sessionEnded(AutoTuneSessionEnd(quitRequested: true, presents: 2400, seconds: 90))
        waitForAnalysis()
        // A change confined to FEX leaves prior wins and the pause intact.
        let next = try session(47, expects: [.submission], profile: fallback)
        precondition(next.hold && next.fex == nil && next.wins == approved.wins)
        try Data(own.utf8).write(to: config, options: .atomic)
    }

    // The existing Apple-features option may already be a retained win.
    // Its receipt and the AFP diagnostic are numeric, the fold receipt boolean.
    static func checkAppleFeaturesStack() {
        let profile = DeckTuneProfile(fingerprint: "test", resolution: "1280x720", bits: 64,
                                      processors: 8, api: nil, keys: [], cpuOverride: false)
        let launch = "[bcd] library launch game.exe\n"
        let features = "AFP=1,FLAGM=1,LRCPC2=1,FRINTTS=0,RPRES=1,CSSC=1,MOPS=0"
        let probe = "[WineProc] FEX host feature probe: \(features)\n"
        let old = AutoTune.echo(DeckTuneOption.instructions.line) + "\n"
            + "FEX: apple-features-v1 madeira-bcd CSSC=1 FRINTTS=0 RPRES=1 (MADEIRA_FEX_APPLE_FEATURES=1)\n"
        let ec = "FEX: ml1231 iOS ARM64EC host features: LRCPC2=1 AFP=0 (probe \(features))\n"
        let prefix = launch + probe + old + ec + "GLaDiOS: branch moves=false setcc=false\n"
        let echo = AutoTune.echo(DeckTuneFEX.scalar.line) + "\n"
        let on = "GLaDiOS: scalar fold=true bitfields=false simd=true lea=false\n"
        let off = on.replacingOccurrences(of: "fold=true", with: "fold=false")
        func check(_ text: String, _ stage: DeckTuneFEX.Stage) -> Bool {
            var ticket = DeckTuneRun(id: UUID(), profile: profile, kept: [.instructions], trial: nil, source: .session,
                                     testing: true, repair: false, blocked: nil,
                                     fex: .init(option: .scalar, stage: stage, series: String(repeating: "b", count: 64)))
            let scanner = AutoTuneLogScanner(signals: ticket.signals)
            scanner.feed(Data(text.utf8))
            scanner.finish()
            return ticket.check(scanner.counts[...])
        }
        precondition(check(prefix + off, .baseline))
        precondition(check(prefix + echo + on, .trial))
        precondition(!check(prefix + echo + off, .trial))
        precondition(!check(launch + probe + ec + echo + on, .trial))
        precondition(!check(prefix + echo + on.replacingOccurrences(of: "fold=true", with: "fold=1"), .trial))
    }

    // The file can still change after handoff. Score only the same effective
    // sibling set as the control, including a requested but gated-off switch.
    static func siblingReceipts() {
        for bits in [32, 64] {
            let profile = DeckTuneProfile(fingerprint: "probe", resolution: "1280x720", bits: bits,
                                          processors: 8, api: nil, keys: [], cpuOverride: false)
            func sample(_ fps: Int) -> DeckTuneSample {
                DeckTuneSample(source: .session, seconds: 60, frames: UInt64(fps * 60), p99: 1200 / Double(fps),
                               worst: 100, stalls: 0, stallSeconds: 0, generated: 0, cap: 60, thermal: 0, lowPower: false)
            }
            for requested in [false, true] {
                let values: [String: DeckTuneFEX.Setting] = requested ? [DeckTuneFEX.simd.key: .on] : [:]
                let context = DeckTuneFEX.Context(build: "standard", series: DeckTuneFEX.reviewedSeries,
                                                  bits: bits, keys: [], snapshot: .init(settings: values))!
                func measure(_ state: inout DeckTuneSearch, simd: Bool, fps: Int) -> DeckTuneEvent.Result {
                    if let request = state.fex?.descriptor, request.stage.isTest { state.change(.approveFEX(request)) }
                    var ticket = state.prepare(profile, ask: false, repair: false, translator: context)
                    let on = ticket.fex!.applies
                    var lines = ["[bcd] library launch game.exe"] + ticket.lines.map(AutoTune.echo)
                    if bits == 32 {
                        lines += ["[WineProc] FEX host feature probe: AFP=0,FLAGM=1",
                                  "GLaDiOS: WoW64 bitfields=false simd=\(simd) scalar=\(on)"]
                    } else {
                        lines += ["FEX: ml1231 iOS ARM64EC host features: LRCPC2=1 AFP=0 (probe none)",
                                  "GLaDiOS: scalar fold=\(on) bitfields=false simd=\(simd) lea=false",
                                  "GLaDiOS: branch moves=false setcc=false"]
                    }
                    let scanner = AutoTuneLogScanner(signals: ticket.signals)
                    scanner.feed(Data(lines.joined(separator: "\n").utf8))
                    scanner.finish()
                    let verified = ticket.check(scanner.counts[...])
                    return state.finish(ticket, sample: sample(fps), played: true, compatible: true, verified: verified)!.result
                }
                for active in [false, true] {
                    var state = DeckTuneSearch()
                    state.enabled = true
                    state.profile = profile
                    state.baseline = sample(43)
                    state.change(.startFEX(.scalar, context))
                    let result = measure(&state, simd: active, fps: 45)
                    if active && !requested {
                        precondition(result == .skipped && state.fex == nil && state.hold)
                        continue
                    }
                    precondition(result == .baseline)
                    for (rate, expected) in [(49, DeckTuneEvent.Result.pending), (51, .accepted), (53, .retained)] {
                        var changed = state
                        precondition(measure(&changed, simd: !active, fps: rate) == .skipped)
                        precondition(changed.fex == nil && changed.hold && changed.latest?.delta == nil)
                        precondition(measure(&state, simd: active, fps: rate) == expected)
                    }
                }
            }
        }
        print("PASS: fixed FEX controls, gated siblings, and module changes after handoff in both guest modes")
    }

    static func receiptBoundaries() throws {
        let launch = "[bcd] library launch game.exe\n"
        for bits in [32, 64] {
            let profile = DeckTuneProfile(fingerprint: "test", resolution: "1280x720", bits: bits,
                                          processors: 8, api: nil, keys: [], cpuOverride: false)
            for option in DeckTuneFEX.allCases {
                let scalar = option == .scalar, fields = option == .bitfields, simd = option == .simd
                let ec = "GLaDiOS: scalar fold=\(scalar) bitfields=\(fields) simd=\(simd) lea=\(option == .lea)\n"
                    + "GLaDiOS: branch moves=\(option == .branchMoves) setcc=\(option == .setCC)\n"
                let wow = "GLaDiOS: WoW64 bitfields=\(fields) simd=\(simd) scalar=\(scalar)\n"
                let correct = bits == 64 ? ec : wow
                let other = bits == 64 ? wow : ec
                let off = correct.replacingOccurrences(of: "true", with: "false")
                let echo = AutoTune.echo(option.line) + "\n"
                let req = DeckTuneFEX.Request(option: option, stage: .trial, series: String(repeating: "b", count: 64))
                func verify(_ text: String, baseline: Bool = false) -> Bool {
                    let request = baseline ? DeckTuneFEX.Request(option: option, stage: .baseline, series: req.series) : req
                    var ticket = DeckTuneRun(id: UUID(), profile: profile, kept: [], trial: nil, source: .session,
                                             testing: true, repair: false, blocked: nil, fex: request)
                    let scanner = AutoTuneLogScanner(signals: ticket.signals)
                    for byte in text.utf8 { scanner.feed(Data([byte])) }
                    scanner.finish()
                    return ticket.check(scanner.counts[...])
                }
                if bits == 32 && (option == .lea || option == .branchMoves || option == .setCC) {
                    precondition(!verify(launch + echo + ec))
                    continue
                }
                let noAFP = bits == 32 ? "[WineProc] FEX host feature probe: AFP=0,FLAGM=1\n"
                    : "FEX: ml1231 iOS ARM64EC host features: LRCPC2=1 AFP=0 (probe AFP=1,FLAGM=1)\n"
                precondition(verify(launch + off + noAFP, baseline: true))
                precondition(!verify(launch + correct + noAFP, baseline: true))
                if bits == 64 {
                    for fragment in ec.split(separator: "\n") {
                        let one = String(fragment) + "\n"
                        let control = one.replacingOccurrences(of: "true", with: "false")
                        precondition(!verify(launch + control + noAFP, baseline: true))
                        precondition(!verify(launch + echo + one))
                        precondition(!verify(launch + off + control + noAFP, baseline: true))
                        precondition(!verify(launch + echo + ec + one))
                    }
                    precondition(verify(launch + echo + ec + ec))
                }
                if scalar {
                    precondition(!verify(launch + off, baseline: true))
                    let wrong = bits == 32 ? "[WineProc] FEX host feature probe: AFP=1,FLAGM=1,AFP=0,\n"
                        : "FEX: ml1231 iOS ARM64EC host features: LRCPC2=1 AFP=1 (probe AFP=0,FLAGM=1)\n"
                    precondition(!verify(launch + off + wrong, baseline: true))
                    precondition(!verify(launch + off + noAFP + wrong, baseline: true))
                    precondition(!verify(launch + echo + correct + wrong))
                    if bits == 64 {
                        let prefix = "FEX: ml1231 iOS ARM64EC host features: "
                        precondition(verify(launch + off + prefix + "LRCPC2=0 AFP=0 (probe none)\n", baseline: true))
                        for bad in ["LRCPC2=0 AFP=10", "LRCPC2=1 AFP=00", "LRCPC2=1 XAFP=0",
                                    "LRCPC2=1 AFP=false", "LRCPC2=0", "AFP=0"] {
                            precondition(!verify(launch + off + prefix + bad + " (probe AFP=0,FLAGM=1)\n", baseline: true))
                        }
                        precondition(!verify(launch + off + "[WineProc] FEX host feature probe: AFP=0,FLAGM=1\n", baseline: true))
                    }
                }
                precondition(verify(launch + echo + correct))
                precondition(!verify(launch + echo + correct + "[madeira-env] ml1062 GLADIOS_FEX_\(option.rawValue)=0\n"))
                precondition(!verify(launch + echo + other))
                precondition(!verify(launch + echo + correct + off))
                precondition(!verify(launch + echo + off + other))
                precondition(!verify(launch + echo + correct + "[madeira-env] game GLADIOS_FEX_\(option.rawValue)=0\n"))
                precondition(!verify(launch + echo))
                precondition(!verify(launch + correct))
                let previous = correct.split(separator: "\n").map { "[prev-tail] " + $0 + "\n" }.joined()
                precondition(!verify(launch + echo + previous))
                precondition(!verify(launch + echo + correct + launch + echo + other))
            }
        }
    }
}
