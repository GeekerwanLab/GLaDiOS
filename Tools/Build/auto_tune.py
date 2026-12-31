# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Attach per-game performance trials to the existing launch and exit hooks."""


def _prompts(read, replace, section):
    # The standalone app now formats pending actions before inserting game text.
    # Reject a partial update, including the newer optional reason overloads.
    def require(unit, present, *anchors):
        for anchor in anchors:
            count = read(unit).count(anchor)
            if count != int(present):
                raise ValueError((unit, anchor, count, "expected", int(present)))

    localized = "struct AutoTuneText {" in read("AutoTune")
    reason_call = "AutoTuneState.deckRuleReason(id, pending:"
    pending = localized and reason_call in read("AutoTune")
    language = '        switch UserDefaults.standard.object(forKey: "GLaDiOS.interfaceLanguage")'
    require("AutoTune", localized, "struct AutoTuneText {", "let chinese: Bool", language,
            "func deckText(_ zh: String, _ en: String)", "func message(waitingForApproval: Bool)",
            "var candidateReason: String?", "candidateReason: after.candidateRule.")
    require("AutoTuneAsk", True, "static func message(_ offer: AutoTuneOffer)",
            "static func pageStatus(_ lines: [String])")
    require("AutoTuneAsk", localized, "offer.message(waitingForApproval: asks(offer))", "AutoTuneText().deckText(")
    require("AutoTuneAsk", not localized, "offer.message.replacingOccurrences(", '.replacingOccurrences(of: " Restart ',
            '+ "\\n\\n选择')
    display = "AutoTuneAsk.asks(offer) ? AutoTuneAsk.message(display) : display.message"
    require("AutoTuneViews", not localized, "Text(" + display + ")")
    require("AutoTuneViews", localized, "let message = " + display,
            "display.state.candidate == nil ? Text(message) : Text(verbatim: message)")
    require("AutoTune", pending, reason_call)
    require("AutoTuneCore", True, "func deckRuleReason(_ id: String)")
    require("AutoTuneCore", pending, "func deckRuleReason(_ id: String, pending: Bool)")
    if localized:
        # Match the host's ChineseInterface instead of reading a second preference.
        section("AutoTune", language, "\n    }",
                '        chinese = Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true')
        replace("AutoTune", '            default: return "ended"', '''            case "ran": return "ran normally"
            case "quit": return "quit"
            case "inconclusive": return "inconclusive (not scored)"
            default: return "ended"''')
        return
    replace("AutoTuneAsk", 'offer.message.replacingOccurrences(of: "The next start tries: ", with: "Auto-tune would try: ")',
            '''offer.message.replacingOccurrences(of: "下次启动将尝试 ", with: "建议下次尝试 ")''')
    section("AutoTuneAsk", '            .replacingOccurrences(of: " Restart ', '            + "\\n\\n选择',
            '''            .replacingOccurrences(of: " 请重启 GLaDiOS 后再试。", with: "")
''')
    section("AutoTuneAsk", '    static func pageStatus(_ lines: [String]) -> String {', '\n    }',
            r'''    static func pageStatus(_ lines: [String]) -> String {
        "建议尝试 \(lines.joined(separator: "、"))。确认后才会在下次启动时应用。"''')


def integrate(replace, section, read):
    _prompts(read, replace, section)
    unit = "AutoTune"

    def patch(old, new):
        replace(unit, old, new)

    # Keep existing callers reading the current file. The performance planner
    # can also supply the exact text it parses during this synchronous call.
    patch('''    static func fingerprint(_ entry: LibraryEntry) -> String {
        let p = entry.windowsPath
        let text = GameProfile(windowsPath: p).text +''',
          '''    static func fingerprint(_ entry: LibraryEntry) -> String {
        fingerprint(entry, savedText: GameProfile(windowsPath: entry.windowsPath).text)
    }

    static func fingerprint(_ entry: LibraryEntry, savedText: String) -> String {
        let p = entry.windowsPath
        let text = savedText +''')

    # Reuse the real writer for the native read limit. A profile's leading
    # BOM is only valid at byte zero, not after an inserted comment.
    anchor = "    /// Makes `text` the running game's lines: written and exported as"
    replace("MadeiraConfig", anchor, r'''    static func profileBody(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    static func mergedGame(_ text: String, profile: String, url: URL) -> String {
        let merged = (text.hasSuffix("\n") ? text : text + "\n")
            + "# BCD: the game's own file (\(url.lastPathComponent)), after the lines above so it wins\n"
            + profileBody(profile)
        return merged.hasSuffix("\n") ? merged : merged + "\n"
    }

''' + anchor)
    # A last-minute profile repair with no entry must not insert a header
    # in front of an overlay that already fits the native reader's limit.
    section("MadeiraConfig", '                let merged = (text.hasSuffix(',
            '                try FileManager.default.createDirectory',
            '                let merged = pairs.isEmpty ? profileText : mergedGame(text, profile: profileText, url: profileURL)\n')
    replace("MadeiraConfig", r'try (merged.hasSuffix("\n") ? merged : merged + "\n").write(to: u,',
            'try merged.write(to: u,')

    patch("    private static var armed: Marker?", """    private static var armed: Marker?
    static var deckRun: DeckTuneRun? { armed?.deckRun }
    static func deckSample(_ sample: DeckTuneSample?, rejected: Bool = false) {
        armed?.deckSample = sample
        armed?.deckRun?.rejectedByPlayer = rejected
    }""")
    patch("        var layer: [String]?", """        var layer: [String]?
        var deckRun: DeckTuneRun?
        var deckSample: DeckTuneSample?""")
    patch("    static func exportLayer(for entry: LibraryEntry) -> [String: String] {",
          """    static func exportLayer(for entry: LibraryEntry, measure: Bool = true) -> [String: String] {
        DeckTuneLive.clearPreparation(for: entry)""")
    replace("LibraryBCD", "static func applyLibrary(_ entry: LibraryEntry, sessionLog: Bool = true, dockFolderPrepared: Bool = false)",
            "static func applyLibrary(_ entry: LibraryEntry, sessionLog: Bool = true, measure: Bool = true, dockFolderPrepared: Bool = false)")
    replace("LibraryBCD", "AutoTune.exportLayer(for: entry)", "AutoTune.exportLayer(for: entry, measure: measure)")
    replace("ContentView", "let layer = BCDLaunch.applyLibrary(profile, sessionLog: false, dockFolderPrepared: true)",
            "let layer = BCDLaunch.applyLibrary(profile, sessionLog: false, measure: originalProfile != nil, dockFolderPrepared: true)")
    replace("ContentView", "        let launchLayer = BCDLaunch.applyLibrary(entry, sessionLog: false)",
            """        let launchLayer = BCDLaunch.applyLibrary(entry, sessionLog: false)
        let preparation = DeckTuneLive.preparationID""")
    replace("ContentView", """            do { try entry.prepareServicesScript() }
            catch {""", """            do { try entry.prepareServicesScript() }
            catch {
                DeckTuneLive.cancelPreparation(path: entry.windowsPath, id: preparation)""")
    replace("ContentView", "            let dockTuned = exportDockLayer()",
            """            let dockTuned = exportDockLayer()
            let preparation = DeckTuneLive.preparationID""")
    replace("ContentView", "        library.begin(savedEntry, remember: !BCDLaunchersLive.isSetup(savedEntry))",
            """        DeckTuneLive.checkSteamLaunch(preparation)
        library.begin(savedEntry, remember: !BCDLaunchersLive.isSetup(savedEntry))""")
    replace("ContentView", "            beginRecordedSession(originalProfile)",
            """            DeckTuneLive.checkSteamLaunch(preparation, dockGame: game.id,
                installing: DockInstallers.installsOnly || DockInstallers.script != nil,
                ea: DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption), tuned: dockTuned)
            beginRecordedSession(originalProfile)""")
    patch("        let lines = layer.filter { !blocked.contains(AutoTuneRules.key($0)) }",
          """        let compatibility = layer.filter { !blocked.contains(AutoTuneRules.key($0)) }
        var performance = measure ? DeckTuneLive.prepare(entry, state: s, blockedKeys: blocked) : nil
        var lines = compatibility + (performance?.run.lines ?? [])
        if lines.isEmpty { DeckTuneLive.stage(performance, for: entry) }""")
    patch("        var own = profile.text", """        let savedProfile = profile.text
        var own = MadeiraConfig.profileBody(savedProfile)
        let keys = DeckFEXOptions.configurationKeys
        let savedFEX = keys.isEmpty ? nil : MadeiraConfig.FEXOverrides(Data(own.utf8), keys: keys)""")
    patch("        let raised = Set(lines.filter { line in", "        let raised = Set(compatibility.filter { line in")
    # Swift treats CRLF as a single Character. Splitting by LF Character
    # could drop every following setting along with a raised recommendation.
    patch(r'own = own.split(separator: "\n", omittingEmptySubsequences: false).filter { raw in',
          '''let rows = own.utf8.split(separator: 10, omittingEmptySubsequences: false)
            own = rows.map { String(decoding: $0, as: UTF8.self) }.filter { raw in''')
    section(unit, '        var text = "# BCD auto-tune, attempt ', '            LogStore.shared.log("[autotune]',
            r'''        func render(_ lines: [String]) -> String {
            var text = "# BCD auto-tune, attempt \(s.attempts.count)\n" + lines.joined(separator: "\n") + "\n"
            if !own.isEmpty {
                text += "# the game's own file (\(profile.url?.lastPathComponent ?? "")), after the lines above so it wins\n" + own
            }
            let result = text.hasSuffix("\n") ? text : text + "\n"
            return savedFEX?.repairing(result) ?? result
        }
        var text = render(lines)
        if performance?.run.applied.isEmpty == false,
           DeckTuneLive.launchConfig(text, at: launch, launch: entry.gameConfigText).utf8.count > DeckTuneLive.nativeLimit {
            LogStore.shared.log("[autotune] launch config exceeds native read limit; skipping all performance settings")
            performance = nil
            lines = compatibility
            guard !lines.isEmpty else { return [:] }
            text = render(lines)
        }
        do {
            try text.write(to: launch, atomically: true, encoding: .utf8)
            guard setenv("MADEIRA_CFG_GAME", launch.path, 1) == 0 else { return [:] }
            DeckTuneLive.stage(performance, for: entry, text: text, savedProfile: savedProfile)
''')
    patch("        guard enabled, eligible(entry), !dockWithoutEntry, isOn(entry.windowsPath), let url = markerURL else { return }",
          """        let url = enabled && eligible(entry) && !dockWithoutEntry && isOn(entry.windowsPath) ? markerURL : nil
        let run = DeckTuneLive.begin(entry, allow: remember && url != nil)
        guard let url else { return }""")
    anchor = "        if let d = try? JSONEncoder().encode(m) { try? d.write(to: url, options: .atomic) }\n        armed = m"
    patch(anchor, "        m.deckRun = run\n" + anchor)
    patch("        armed = nil\n        m.end = end", """        armed = nil
        if let run = m.deckRun, run.researchFiles != nil {
            m.deckRun?.researchExportMatched = DeckFEXOptions.trialReader.finish(run.id)
        }
        m.end = end""")
    patch("    static func reset(_ windowsPath: String) {", """    static func reset(_ windowsPath: String) {
        try? DeckTuneLive.store(windowsPath)?.reset()""")
    replace("LibraryBCD", "(AutoTune.stateURL(old), AutoTune.stateURL(new))]",
            """(AutoTune.stateURL(old), AutoTune.stateURL(new)),
                           (DeckTuneLive.store(old)?.url, DeckTuneLive.store(new)?.url)]""")

    # One pass over the log. Preserve the compatibility candidate at the
    # suffix, including its opt-in DLL handling. A clean quit can produce a
    # performance decision too, so a rapid relaunch must wait off-main.
    patch("let holdsNextStart = !end.quitRequested || end.crashStatus != nil",
          "let holdsNextStart = m.deckRun?.testing == true || !end.quitRequested || end.crashStatus != nil")
    # A marker recovered at startup may already have lost its rotated log.
    anchor = "let log = findLog(inode: m.logInode) else {"
    patch(anchor, anchor + """
            DeckTuneLive.cancel(m.deckRun, path: m.windowsPath, lostLog: true)""")
    # Technical receipts must not crowd actual errors out of the 24-line report.
    replace("AutoTuneCore", "    private var evidenced: [Bool]",
            """    private var evidenced: [Bool]
    private var deckReceipts = 0..<0""")
    replace("AutoTuneCore", "static func scan(_ url: URL, signals: [AutoTuneSignal])",
            "static func scan(_ url: URL, signals: [AutoTuneSignal], receipts: Range<Int> = 0..<0)")
    replace("AutoTuneCore", "        let scanner = AutoTuneLogScanner(signals: signals)",
            """        let scanner = AutoTuneLogScanner(signals: signals)
        scanner.deckReceipts = receipts""")
    replace("AutoTuneCore", """        while let data = try? handle.read(upToCount: chunk), !data.isEmpty {
            scanner.feed(data)
        }""", """        // Release temporary Foundation objects after each chunk even on
        // utility queues whose outer pool spans the whole scan.
        func readChunk() throws -> Bool {
            guard let data = try handle.read(upToCount: chunk), !data.isEmpty else { return false }
            scanner.feed(data)
            return true
        }
        do {
            #if canImport(ObjectiveC)
            while try autoreleasepool(invoking: readChunk) {}
            #else
            while try readChunk() {}
            #endif
        } catch { return nil }""")
    replace("AutoTuneCore", "if !evidenced[i] && evidence.count < 24 {",
            "if !evidenced[i] && evidence.count < 24 && !deckReceipts.contains(i) {")
    patch("        let ruleSignals = AutoTuneEngine.signals(rules)",
          """        let performanceSignals = m.deckRun?.signals ?? []
        let ruleSignals = AutoTuneEngine.signals(rules) + performanceSignals""")
    patch('if report.outcome == "inconclusive", end.deckUnansweredClose(scanner.facts) {',
          'if report.outcome == "inconclusive", m.deckRun?.applied.isEmpty != false, end.deckUnansweredClose(scanner.facts) {')
    patch("        guard let scanner = AutoTuneLogScanner.scan(log, signals: ruleSignals + tried) else { return }",
          """        let receipts = (ruleSignals.count - performanceSignals.count)..<ruleSignals.count
        guard let scanner = AutoTuneLogScanner.scan(log, signals: ruleSignals + tried, receipts: receipts) else {
            DeckTuneLive.cancel(m.deckRun, path: m.windowsPath, lostLog: true)
            return
        }
        // A non-game early return releases the ticket but consumes no attempt.
        var settled = false
        defer { if !settled { DeckTuneLive.cancel(m.deckRun, path: m.windowsPath) } }
        let performanceCounts = scanner.counts.dropLast(tried.count).suffix(performanceSignals.count)""")
    anchor = '        // The app never came back and the log does not say why: ask before deciding anything,'
    patch(anchor, """        let unstable = end.killed || end.crashStatus != nil || scanner.facts.gpuErrors > 0
            || scanner.facts.metalAssertion || scanner.facts.lockFreezeAtQuit || scanner.facts.spinFreezeAtQuit
        if m.deckRun?.applied.isEmpty == false && (!report.played || unstable || m.deckRun?.rejectedByPlayer == true) {
            // Do not start a repair search for a failure with an experimental overlay.
            // The next run will use the previously working configuration.
            settled = true
            let result = DeckTuneLive.finish(m.deckRun, path: m.windowsPath, sample: m.deckSample,
                report: report, compatible: false, counts: performanceCounts)
            if let result {
                let offer = AutoTuneOffer(title: m.title, windowsPath: m.windowsPath, report: report,
                                          state: before, reason: nil, deckEvent: result, deckStopped: true)
                DispatchQueue.main.async { AutoTuneOffers.shared.offer = offer }
            }
            return
        }
""" + anchor)
    patch("        save(after, m.windowsPath)", """        save(after, m.windowsPath)
        settled = true
        let performance = DeckTuneLive.finish(m.deckRun, path: m.windowsPath, sample: m.deckSample,
            report: report, compatible: !unstable && before.candidate == nil && after.kept == before.kept &&
                (after.status == "ok" || after.status == "found"), counts: performanceCounts)""")
    patch(".flatMap { id in AutoTuneState.deckRuleReason(id) ?? rules.first { $0.id == id }?.reason })",
          """.flatMap { id in AutoTuneState.deckRuleReason(id) ?? rules.first { $0.id == id }?.reason },
                                  deckEvent: m.deckRun?.testing == true ? performance : nil)""")
    patch("    var ask = false", """    var ask = false
    var deckEvent: DeckTuneEvent?
    var deckStopped = false""")
    patch("    var headline: String {", r"""    var headline: String {
        if deckStopped { return "《\(title)》已撤回性能调整" }""")
    patch("    var message: String {", """    var message: String {
        if deckStopped, let deckEvent { return deckEvent.summary }""")
    patch('            text += "未添加额外设置。"', '            if deckEvent == nil { text += "未添加额外设置。" }')
    patch("        return text\n    }\n    /// Night round 2026-11-11 (T3 S3)",
          r"""        if let deckEvent, state.status == "ok" || state.status == "found" {
            text += (text.isEmpty ? "" : "\n\n") + deckEvent.summary
        }
        return text
    }
    /// Night round 2026-11-11 (T3 S3)""")
    replace("AutoTuneViews", "            if offer.ask {", """            if offer.deckStopped {
                Button("好", role: .cancel) { offers.offer = nil }
            } else if offer.ask {""")

    # The final recorder snapshot belongs to this session and is already
    # computed before AutoTune.sessionEnded. Do not parse rounded log text.
    recorder = "BCDSessionRecorderLive"
    replace(recorder, "enum BCDSessionRecorder {", """enum BCDSessionRecorder {
    static func deckSettingChanged() { onMain { DeckTuneSampler.shared.settingChanged() } }""")
    replace(recorder, "        bcd_frame_stats_begin()", """        bcd_frame_stats_begin()
        if AutoTune.enabled { DeckTuneSampler.shared.begin(AutoTune.deckRun, entry: entry) }""")
    replace(recorder, "        LogStore.shared.log(summary(partial: false).line())",
            """        let final = summary(partial: false)
        LogStore.shared.log(final.line())
        if AutoTune.enabled {
            let sampler = DeckTuneSampler.shared
            let rejected = sampler.rejected
            AutoTune.deckSample(sampler.end(final), rejected: rejected)
        }""")
    replace("BCDHUDLive", "madeira_gpu_meter_enable(0)", "DeckTuneGPU.hud = false")
    replace("BCDHUDLive", "madeira_gpu_meter_enable(wantGPU ? 1 : 0)", "DeckTuneGPU.hud = wantGPU")
    replace("BCDSessionLive", "        BCDSessionLayer(hud: live.hud, actions: live)",
            """        BCDSessionLayer(hud: live.hud, actions: live)
            .overlay(alignment: .bottom) { if AutoTune.enabled { DeckTuneBanner() } }""")
    replace("BCDSessionLive", "        guard hud.menu == nil else { return }",
            """        guard hud.menu == nil else { return }
        if AutoTune.enabled { DeckTuneSampler.shared.interrupt() }""")
    replace("BCDMenuMore", "        if let activeID = BCDPerfTraceLive.shared.activePerformanceGameID,",
            """        if AutoTune.enabled {
            if let row = DeckTuneSampler.shared.row { rows.append(row) }
            if let feedback = DeckTuneSampler.shared.feedback { rows.append(feedback) }
        }
        if let activeID = BCDPerfTraceLive.shared.activePerformanceGameID,""")
    replace("BCDMenuMore", '        case "mm.performance.sampling":',
            """        case "mm.tune.scene": DeckTuneSampler.shared.start()
        case "mm.performance.sampling":""")
    anchor = "    func setFPS(_ mode: Int) {"
    replace("Library", anchor, anchor + """
        if AutoTune.enabled && fpsMode != mode { BCDSessionRecorder.deckSettingChanged() }""")
    anchor = '''        case "shot.photos": BCDScreenshotLive.toPhotos = on
        case "look.noscroll": input.disableLookScroll = on
        case "eco":'''
    replace("BCDSessionLive", anchor, anchor + """
            if AutoTune.enabled && eco != on { DeckTuneSampler.shared.settingChanged() }""")
    replace("BCDMenuMore", '        case "mm.log.pause": logToggle(on)', '''        case "mm.tune.reject":
            DeckTuneSampler.shared.reject(on)
        case "mm.log.pause": logToggle(on)''')
    for method in ("toggle(_ row: String, _ on: Bool", "choose(_ row: String, _ value: String"):
        head = "    static func " + method + ", refresh: @escaping () -> Void) {"
        replace("BCDMenuMore", head, head + '''
        if AutoTune.enabled && (row == "mm.frames" || row == "mm.upscale" || row.hasPrefix("mm.postfx.")
            || row.hasPrefix("mm.lsfg.") || row.hasPrefix("mm.fgen.")) {
            DeckTuneSampler.shared.settingChanged()
        }''')
    page(replace, section)


def page(replace, section):
    unit = "BCDGamePage"

    def patch(old, new):
        replace(unit, old, new)

    patch("    var waiting: [String] = []", """    var waiting: [String] = []
    var performance: DeckTuneSearch?
    var performanceTranslator: String?
    var asksPerformance = false
    var repairFirst = false
    var performanceUnavailable = false""")
    patch("a.found == b.found && a.waiting == b.waiting",
          """a.found == b.found && a.waiting == b.waiting
            && a.performance == b.performance && a.asksPerformance == b.asksPerformance
            && a.performanceTranslator == b.performanceTranslator
            && a.repairFirst == b.repairFirst && a.performanceUnavailable == b.performanceUnavailable""")
    patch("private struct BCDGameRowView: View {", "struct BCDGameRowView: View {")
    patch("    case tuning\n    case config", """    case tuning
    case tuningShortcut
    case performance(shortcut: Bool)
    case config""")
    patch('        case .tuning: return owner("tuning")', '''        case .tuning: return owner("tuning")
        case .tuningShortcut: return nil
        case .performance(let shortcut): return (shortcut ? .tuningShortcut : .tuning, "game.panel.row.tuning.performance")''')
    patch('        case .tuning: return "Auto-tune"', '''        case .tuning, .tuningShortcut: return "自动调优"
        case .performance: return "性能探索"''')
    patch('        case .tuning: return "game.panel.row.tuning"', '''        case .tuning, .tuningShortcut: return "game.panel.row.tuning"
        case .performance: return "game.panel.row.performance.enable"''')
    patch('        case .tuning:\n', '        case .tuning, .tuningShortcut:\n')
    patch("            if let tuning = model.details.tuning { tuningPage(tuning) }",
          """            if let tuning = model.details.tuning { tuningPage(tuning) }
        case .performance:
            if let tuning = model.details.tuning, tuning.on, tuning.performance != nil {
                DeckTunePanel(model: model,
                    share: { sharing = BCDGameShare(item: $0) })
            } else {
                Text("暂时无法使用性能探索，请返回自动调优。")
            }""")
    patch('        if !tuning.waiting.isEmpty {',
          '''        if tuning.on, let state = tuning.performance {
            rows.append(BCDGameRow(id: "tuning.performance", title: "性能探索", symbol: "speedometer",
                value: state.headline(for: tuning.performanceTranslator), detail: tuning.repairFirst ? "先处理兼容性问题，性能试验已暂缓。" :
                    state.nextStep(ask: tuning.asksPerformance, translator: tuning.performanceTranslator), chevron: true,
                run: { show(.performance(shortcut: page == .tuningShortcut), nil) }))
        } else if tuning.performanceUnavailable {
            rows.append(BCDGameRow(id: "tuning.unavailable", title: "无法读取性能记录",
                detail: "性能试验已停用。请检查存储空间，或撤销自动调优后重新测量。", tone: .warning, still: true))
        }
        if !tuning.waiting.isEmpty {''')
    patch('model.request(.setTuning(!tuning.on))', 'model.request(.setTuning(model.details.tuning?.on != true))')
    patch('            ForEach(rows) { BCDGameRowView(row: $0) }\n            if !history.isEmpty {',
          """            ForEach(rows.prefix(2)) { BCDGameRowView(row: $0) }
            if tuning.on, let event = tuning.performance?.latest, event.sample != nil {
                DeckTuneCard(event: event)
            }
            ForEach(rows.dropFirst(2)) { BCDGameRowView(row: $0) }
            if !history.isEmpty {""")
    patch('BCDEyebrow(text: "What it tried")', 'BCDEyebrow(text: "兼容性记录")')
    patch('message: "The lines it added and what it tried so far are removed. Your own config stays."',
          'message: "将清空兼容性修复、性能试验和记录。你手动保存的游戏配置不变。"')
    patch('title: "Keep what it found", detail:', 'title: "将兼容性修复写入游戏配置", detail:')
    patch('关闭自动调优后仍会保留，调优历史将清空。', '关闭自动调优后仍会保留。性能设置不写入，调优记录将清空。')
    patch('detail: "Removes the lines it added and what it tried."',
          'detail: "清空兼容性修复、性能试验和记录，保留手动配置。"')
    patch('detail: "What it tried and how each start ended, as text."',
          'detail: "包括调优设置、性能记录、错误信息和日志片段。分享前请检查个人信息。"')
    section(unit, '            Text("Off by default. After this game crashes,',
            '                .font(BCDStyle.body(12))',
            '''            Text("启动失败时，自动调优会尝试已知修复。游戏可以正常运行后，可开启性能探索。每次试验需重启 GLaDiOS，手动配置优先。")
''')
    patch("        .onChange(of: hasOptions) { _, has in if !has { closeOptions() } }",
          """        #if !IDECK_PREVIEW
        .onReceive(NotificationCenter.default.publisher(for: DeckTuneLive.changed)) { _ in model.reload() }
        #endif
        .onChange(of: hasOptions) { _, has in if !has { closeOptions() } }""")

    live = "BCDGamePageLive"
    replace("AutoTune", 'default: return "已结束"', '''case "ran": return "正常运行"
        case "quit": return "主动退出"
        case "inconclusive": return "证据不足，未计分"
        default: return "已结束"''')
    replace(live, 'let steps = state.attempts.reversed().map { step -> (title: String, detail: String) in',
            'let steps = state.attempts.suffix(12).reversed().map { step -> (title: String, detail: String) in')
    section(live, '            return (step.rule.map { $0 == "retry"', '\n        }\n        var status: String',
            r'''            let method = step.rule == "retry" ? "相同设置重试" : step.rule == nil ? "常规启动" : "兼容性试验"
            let why = step.rule.flatMap(AutoTuneState.deckRuleReason).map { "\n" + $0 } ?? ""
            return ("\(method) · \(BCDFormat.reportTime(step.date))", words.joined(separator: " · ") + lines + why)''')
    replace(live, "                                 waiting: waiting)", """                                 waiting: waiting)
        if tuned.on, DeckTuneLive.eligible(entry) {
            let performance = try? DeckTuneLive.store(path)?.load()
            d.tuning?.repairFirst = DeckTuneLive.waitingForRepair(state)
            d.tuning?.performance = performance
            d.tuning?.performanceTranslator = DeckTuneLive.translatorIdentity
            d.tuning?.performanceUnavailable = performance == nil
            d.tuning?.asksPerformance = AutoTuneAsk.on
            if performance == nil || performance?.revision != nil { d.tuning?.canUndo = true }
        }""")
    replace(live, '        out.append("starts:")', '''        if let performance = try? DeckTuneLive.store(path)?.load(),
           !performance.history.isEmpty {
            out.append(performance.report(ask: AutoTuneAsk.on, translator: DeckTuneLive.translatorIdentity))
        }
        out.append("starts:")''')
    replace(live, 'case "ok": status = "无需调整即可运行。"', 'case "ok": status = "上次运行无需兼容性修复。"')
    replace("BCDSettingsSections", 'BCDSettingsGroup(title: "After a crash")',
            'BCDSettingsGroup(title: "自动调优与故障诊断")')
    section("BCDSettingsSections", '                                     note: "On by default for every game (each game',
            "                                     isOn: backend.crashTuning)",
            '''                                     note: "默认开启。退出后分析启动问题，并在「游戏详情 › 自动调优」中显示帧率与卡顿。性能探索须为每款游戏单独开启。更改总开关后请重启 GLaDiOS。",
''')
    section("BCDSettingsSections", '                                         note: "Auto-tune still reads the log after a crash,',
            "                                         isOn: backend.asksBeforeFix)",
            '''                                         note: "开启后，新的兼容性修复和每次性能试验均需你确认。可在「游戏详情 › 自动调优」里查看和确认。",
''')
