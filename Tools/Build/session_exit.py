# SPDX-License-Identifier: GPL-3.0-only
"""Do not mistake a recovered startup error for a crash at manual exit."""


def integrate(replace):
    core = 'AutoTuneCore'
    lib = 'Library'
    # A saved analysis can finish before the library has reloaded. Resolve
    # the display copy in the view and keep the original for reports/actions.
    replace('AutoTuneViews', '''    func body(content: Content) -> some View {
        content.alert(offers.offer?.headline ?? "Auto-tune", isPresented: presented, presenting: offers.offer) { offer in''',
            '''    @MainActor private var displayOffer: AutoTuneOffer? {
        guard var copy = offers.offer else { return nil }
        if let entry = library.entries.first(where: { $0.windowsPath == copy.windowsPath }),
           entry.steamAppID != nil {
            copy.title = BCDLiveSessionArt.displayTitle(entry)
        }
        return copy
    }

    func body(content: Content) -> some View {
        let words = displayOffer
        content.alert(words?.headline ?? "自动调优", isPresented: presented, presenting: offers.offer) { offer in''')
    replace('AutoTuneViews', '            Text(AutoTuneAsk.asks(offer) ? AutoTuneAsk.message(offer) : offer.message)',
            '''            let display = words ?? offer
            Text(AutoTuneAsk.asks(offer) ? AutoTuneAsk.message(display) : display.message)''')
    # Use the final online snapshot only. session.c caps it at 65,536
    # entries. An absent title in that snapshot is not a denial of ownership.
    timeout = '                    return "Steam signed in, but the license check for this game timed out. Export the log, then try again."'
    replace('MadeiraDock', timeout, '''                    if fields["session-timeout-still-online"] == "1",
                       let count = fields["session-timeout-subscription-count"].flatMap(Int.init),
                       (1..<65536).contains(count), fields["session-timeout-app-listed"] == "0",
                       fields["session-requested-app-entitled"] == nil, fields["session-requested-app-listed"] == nil {
                        return "Steam 已登录，但本次返回的许可列表中没有这款游戏。请在当前账号的游戏库中核对已安装的版本。"
                    }
''' + timeout)
    replace(lib, '    private var quitRequestedAt: Date?',
            '''    private var quitRequestedAt: Date?
    private var deckCancelledLogin = false
    private var deckOfflineExit = false

    func deckCancelLogin() {
        deckCancelledLogin = true
        requestQuit()
    }''')
    replace(lib, '        quitRequested = false\n        quitRequestedAt = nil;',
            '''        quitRequested = false
        deckCancelledLogin = false
        deckOfflineExit = false
        quitRequestedAt = nil;''')
    # Use the very report that established the game's end. Polling again
    # would read a changing file, and the early-exit code alone is ambiguous.
    # Keep recorder recovery, EA process filtering and the Witcher verdict on one snapshot.
    replace(lib, '        let verdict = DockGameEndRules.verdict(table, places: .standard, grace: grace,',
            '''        var finalDockReport: MadeiraDock.Report?
        let recovered = asked ? nil : DeckDockRecorder.recovered(table, places: .standard, drewFrames: drewFrames)
        let endTable = recovered ?? DeckPartnerPlan.hotPursuitEnd(table, enabled: deckHotPursuit, rendered: rendered, closing: asked) {
            let report = MainActor.assumeIsolated { MadeiraDock.pollReport() }
            return report.result == 0 && report.fields["launch-game-running"] == "1"
                && report.fields["launch-game-ended"] == "1" && report.fields["shutdown-complete"] == "1"
        }
        let verdict = DeckWitcherExit.verdict(endTable, steamID: activeEntry?.steamAppID,
                                              places: .standard, grace: grace,''')
    replace(lib, 'closeRenderedCleanExit: closeRenderedCleanExit) {',
            '''closeRenderedCleanExit: closeRenderedCleanExit || (deckHotPursuit && drewFrames && !asked &&
                                                   endTable != table && MadeiraConfig.flag("MADEIRA_DOCK_END_AFTER_CLEAN_EXIT", fallback: true)) ||
                                                   recovered != nil) {''')
    state = '            return DockHostState(gameRan: report.fields["launch-game-running"] == "1",'
    replace(lib, state, '            finalDockReport = report\n' + state)
    short = '                endedByDockShortExit = DockGameEndRules.shortExitWords('
    replace(lib, short, '''                let hint = finalDockReport?.deckOfflineExitHint(
                    appID: activeEntry?.steamAppID, file: file, status: status,
                    presented: madeira_get_present_count() != launchPresent,
                    crashReported: table.processes.contains { $0.crashReported })
                deckOfflineExit = hint != nil
                endedByDockShortExit = hint ?? DockGameEndRules.shortExitWords(''')
    replace(lib, '                                                 seconds: Date().timeIntervalSince(launchStarted)))',
            '''                                                 seconds: Date().timeIntervalSince(launchStarted),
                                                 deckCancelledLogin: deckCancelledLogin,
                                                 deckWillReportOfflineExit: deckOfflineExit && MadeiraConfig.flag("MADEIRA_EXIT_REPORT"),
                                                 deckWillReportDockFailure: endedByDockFailure != nil &&
                                                     MadeiraConfig.flag("MADEIRA_EXIT_REPORT"),
                                                 deckWillReportCrash: crashed && sawProcess && !quitRequested &&
                                                     MadeiraConfig.flag("MADEIRA_EXIT_REPORT")))''')
    replace('BCDSessionLive', 'if !model.launching { model.requestQuit() }',
            'if !model.launching { model.deckCancelLogin() }')

    # Reuse the existing scanner's matched signal, frame samples and close
    # marker. No extra log pass, frame polling, path or process name heuristics.
    replace(core, '    var presentsLogged = 0', '''    var presentsLogged = 0
    var deckExecAt: Int?
    var deckIllegalAt: Int?
    var deckEarlyEvidence: Int?
    var deckPresentsAtClose: Int?
    var deckForcedAfterClose: Bool?
    var deckSteamInitDialog: Bool?''')
    replace(core, '    private let needles: [[[UInt8]]]',
            '''    private let needles: [[[UInt8]]]
    private let deckExecSignal: Int?
    private let deckIllegalSignal: Int?
    private let deckAdapterSignal: Int?
    private var deckAdapterWarning = false''')
    replace(core, '        usePairs = pairFilter',
            '''        usePairs = pairFilter
        deckIllegalSignal = signals.firstIndex { $0.has == ["Unhandled exception code c000001d"] }
        deckExecSignal = signals.firstIndex { $0.has == ["[code-buffer]", "EXEC ALLOC FAILED even at"] }
        deckAdapterSignal = signals.firstIndex { $0.has == [#"OutputDebugStringA: "Missing interface adapter for SteamUtils011"#] }''')
    replace(core, '        counts[i] += 1\n        if firstLine[i] == 0',
            '''        counts[i] += 1
        if i == deckExecSignal { facts.deckExecAt = facts.presentsLogged }
        if i == deckIllegalSignal { facts.deckIllegalAt = facts.presentsLogged }
        if i == deckAdapterSignal { deckAdapterWarning = true }
        if firstLine[i] == 0''')
    replace(core, '            for i in sinceLaunch { counts[i] = 0 }',
            '''            for i in sinceLaunch { counts[i] = 0 }
            facts.deckExecAt = nil
            facts.deckIllegalAt = nil
            facts.deckEarlyEvidence = nil
            facts.deckPresentsAtClose = nil
            facts.deckForcedAfterClose = nil
            deckAdapterWarning = false
            facts.deckSteamInitDialog = nil''')
    # Wine's ANSI window dump can replace every Chinese character with '?'.
    # Match a Static error after the actual Steam diagnostic. A warning alone
    # occurs in working games too. Do not add any window text to the report.
    anchor = '            // A caption alone ("Critical error")'
    replace(core, anchor, '''            if deckAdapterWarning, !facts.quitRequested, !facts.frameSeen,
               text.contains("SteamAPI"), S.find(l, S.deckStaticControl) != nil,
               text == "????? SteamAPI????? Steam ??????????????????????" ||
                text.contains("无法初始化 SteamAPI") || text.contains("Unable to initialize SteamAPI") {
                facts.deckSteamInitDialog = true
            }
''' + anchor)
    replace(core, '    private static let mWinName =',
            '''    private static let deckStaticControl = Array(" class='Static' ".utf8)
    private static let mWinName =''')
    replace(core, '            facts.presentsLogged = max(facts.presentsLogged, Int(v))',
            '''            // Only accept an actual early sample. A large gap
            // between the first and last samples is not proof of recovery.
            if facts.presentsLogged < 600, v >= 600, v < 3000 {
                facts.deckEarlyEvidence = facts.crashEvidence
            }
            facts.presentsLogged = max(facts.presentsLogged, Int(v))''')
    replace(core, '                facts.launcherErrorBeforeQuit = facts.launcherErrors > 0',
            '''                facts.deckPresentsAtClose = facts.presentsLogged
                facts.launcherErrorBeforeQuit = facts.launcherErrors > 0''')
    replace(core, '    private static let mQuit =',
            '''    private static let deckForcedEnd = Array("[force-end] player ended the game ".utf8)
    private static let mQuit =''')
    replace(core, '        if S.find(l, S.mQuit) != nil {',
            '''        if facts.quitRequested, facts.deckForcedAfterClose != true,
           S.find(l, S.deckForcedEnd) != nil {
            facts.deckForcedAfterClose = true
        }
        if S.find(l, S.mQuit) != nil {''')
    replace(core, '    var limitMB: Int?\n}',
            '''    var limitMB: Int?
    var deckCancelledLogin: Bool? = nil
    var deckWillReportOfflineExit: Bool? = nil
    var deckWillReportDockFailure: Bool? = nil
    var deckWillReportCrash: Bool? = nil

    // The library already presents the crash code. Keep the analysis and
    // report history, but don't stack an unchanged, empty suggestion on it.
    func deckRepeatedNoFix(_ report: AutoTuneReport, before: AutoTuneState, after: AutoTuneState) -> Bool {
        deckWillReportCrash == true && sawProcess && !quitRequested && !killed &&
        crashStatus != nil && userSaid == nil && report.outcome == "crashed" &&
        report.matched.isEmpty && report.dialogs.isEmpty &&
        before.status == "stuck" && after.status == "stuck" &&
        before.attempts.last?.outcome == report.outcome &&
        before.attempts.last?.stage == report.stage &&
        before.candidate == nil && after.candidate == nil &&
        !after.asksSuggestion && before.kept == after.kept && before.tried == after.tried &&
        before.fingerprint != nil && before.fingerprint == after.fingerprint
    }

    // Library already presented the pool error before Wine started. A
    // placement rule (e.g. pool-window-cut) can still fix the next launch.
    // Let the engine match it before deciding whether to score this run.
    func deckUnmatchedPoolFailure(_ f: AutoTuneLogFacts, report: AutoTuneReport) -> Bool {
        !sawProcess && !killed && !quitRequested && userSaid == nil && crashStatus == nil &&
        (presents ?? 0) == 0 && f.jitPoolFailed && !f.jitDebuggerUnanswered &&
        !f.dockGameRunning && !f.gameWindowSeen && !f.frameSeen && f.presentsLogged == 0 &&
        f.crashEvidence == 0 && f.gpuErrors == 0 && f.dialogs.isEmpty &&
        report.outcome == "exited-early" && report.matched.isEmpty
    }

    // Dock records a pre-launch Steam timeout as exit status 34. The library
    // already reports the reason. Don't score the game's current candidate
    // when the game never ran or offer to tune a network problem.
    func deckReportedSteamTimeout(_ f: AutoTuneLogFacts, matches: [String]) -> Bool {
        deckWillReportDockFailure == true && sawProcess && !quitRequested &&
        !killed && userSaid == nil && (crashStatus == nil || crashStatus == 34) &&
        (presents ?? 0) == 0 && matches == ["dock-licence-list-timeout"] &&
        f.dock && !f.dockGameRunning && !f.dockGameEnded && !f.gameWindowSeen && !f.frameSeen &&
        f.presentsLogged == 0 && (f.exitStatus == nil || f.exitStatus == 34) &&
        f.unhandled == 0 && f.gpuErrors == 0 && !f.runtimeErrorDialog && f.dialogs.isEmpty
    }

    // Steam started the process offline. A second prompt to tune the same
    // settings would consume a trial without testing whether they work.
    func deckReportedOfflineExit(_ f: AutoTuneLogFacts, report: AutoTuneReport) -> Bool {
        deckWillReportOfflineExit == true && sawProcess && !quitRequested && !killed &&
        userSaid == nil && crashStatus == nil && presents == 0 && f.closedBeforePicture && f.dock &&
        f.dockGameRunning && f.dockGameEnded && !f.gameWindowSeen && !f.frameSeen &&
        f.presentsLogged == 0 && f.crashEvidence == 0 && f.gpuErrors == 0 && f.dialogs.isEmpty &&
        report.outcome == "exited-early" && report.matched.isEmpty
    }

    func deckSteamInitFailed(_ f: AutoTuneLogFacts) -> Bool {
        sawProcess && !killed && userSaid == nil && crashStatus == nil &&
        (presents ?? 0) == 0 && f.dock && f.noFrames && f.deckSteamInitDialog == true
    }

    func deckStoppedBeforePlay(_ f: AutoTuneLogFacts) -> Bool {
        deckCancelledLogin == true && quitRequested && !killed && userSaid == nil &&
        crashStatus == nil && f.crashEvidence == 0 && !f.closedBeforePicture &&
        !f.dockGameRunning && !f.frameSeen && (presents ?? 0) == 0 &&
        f.presentsLogged == 0 && f.gpuErrors == 0 && f.dialogs.isEmpty
    }

    // A failed Close can leave a responsive renderer presenting a blank
    // loading screen indefinitely. A force end proves neither success nor
    // failure. Preserve crash/hang detection and the user's own assessment.
    func deckUnansweredClose(_ f: AutoTuneLogFacts) -> Bool {
        sawProcess && quitRequested && !killed && userSaid == nil && f.dock &&
        f.quitRequested && f.deckForcedAfterClose == true
    }

    func deckRecoveredBeforeClose(_ f: AutoTuneLogFacts) -> Bool {
        // An exception in a companion can be reported after the first frame.
        // Require a game window and thousands of subsequent presents before
        // the *first* explicit close request. A new error invalidates the proof.
        // An illegal instruction by itself is a real failure signal. Only
        // accept the observed startup sequence at the first logged present,
        // with exactly one unhandled exception and two early failure exits.
        let firstPresentFault = f.deckIllegalAt == 1 && f.unhandled == 1 &&
            f.errorExits == 2 && f.deckExecAt == nil
        guard quitRequested, sawProcess, !killed, userSaid == nil, crashStatus == nil,
              f.dock, f.dockGameRunning, f.gameWindowSeen, f.quitRequested,
              f.frameSeen, f.presentsCounted == true, f.stage >= 4,
              firstPresentFault || (f.deckExecAt ?? Int.max) < 600,
              let count = f.deckEarlyEvidence, count > 0,
              count == f.crashEvidenceAtQuit, count == f.crashEvidence,
              let close = f.deckPresentsAtClose, close >= 6000, f.presentsLogged >= close,
              f.exitStatus == nil, f.dialogs.isEmpty, !f.runtimeErrorDialog,
              !f.closedBeforePicture, !f.launcherErrorBeforeQuit,
              !f.lockFreezeAtQuit, !f.spinFreezeAtQuit, f.gpuErrors == 0 else { return false }
        return true
    }
}''')
    anchor = '        if f.dockNeverDrew && crashStatus == nil && !crashedInLog { return "exited-early" }'
    replace(core, anchor, anchor + '''
        if end.deckSteamInitFailed(f) && !crashedInLog { return "exited-early" }
        if end.deckUnansweredClose(f) {
            if end.deckRecoveredBeforeClose(f) { return "inconclusive" }
            return crashStatus != nil || crashedInLog ? "crashed" : "inconclusive"
        }''')
    anchor = '        report.matched = rules.filter { rule in'
    replace(core, anchor, anchor + '''
            if rule.id == "dock-steam-client-lacks-interface-adapter", r.outcome == "exited-early",
               end.deckSteamInitFailed(f) { return true }''')
    replace(core, '        if crashStatus != nil || crashedInLog { return "crashed" }',
            '''        if end.deckRecoveredBeforeClose(f) { return "quit" }
        if crashStatus != nil || crashedInLog { return "crashed" }''')
    # Preserve the existing successful-session reconciliation and diagnostics.
    # Ask about recommendations or a changed tuning candidate as usual.
    report = '        var report = AutoTuneEngine.report(end, scanner, rules: rules, signals: ruleSignals + tried)'
    replace('AutoTune', report, '''        if end.deckStoppedBeforePlay(scanner.facts) {
            LogStore.shared.log("[autotune] sign-in cancelled before play, no score")
            return
        }
''' + report + '''
        if end.deckUnmatchedPoolFailure(scanner.facts, report: report) {
            LogStore.shared.log("[autotune] JIT placement failed before Wine, no matching rule, no score")
            return
        }
        if end.deckReportedSteamTimeout(scanner.facts, matches: report.matched) {
            LogStore.shared.log("[autotune] Steam timed out before play, already reported by the library, no score")
            return
        }
        if end.deckReportedOfflineExit(scanner.facts, report: report) {
            LogStore.shared.log("[autotune] early exit after Steam fell back to offline mode, no score")
            return
        }
        if report.outcome == "inconclusive", end.deckUnansweredClose(scanner.facts) {
            LogStore.shared.log("[autotune] game did not respond to Close, no score")
            return
        }''')
    offer = '        let offer = AutoTuneOffer(title: m.title, windowsPath: m.windowsPath, report: report, state: after,'
    replace('AutoTune', offer, '''        if end.deckRepeatedNoFix(report, before: before, after: after) {
            LogStore.shared.log("[autotune] no new suggestion after the library crash report")
            return
        }
        if report.outcome == "quit", end.deckRecoveredBeforeClose(scanner.facts),
           before.candidate == nil, before.kept == after.kept, !after.asksSuggestion,
           after.status == "ok" || after.status == "found" {
            LogStore.shared.log("[autotune] early launch error, play continued until manual close")
            return
        }
''' + offer)
    replace('AutoTune', "Export the auto-tune report on the game's page, under Auto-tune, to report it.",
            '可在游戏详情的「自动调优」中导出报告。')
    replace('AutoTune', '.flatMap { id in rules.first { $0.id == id }?.reason })',
            '.flatMap { id in AutoTuneState.deckRuleReason(id) ?? rules.first { $0.id == id }?.reason })')

    # Translate the rule on read. Existing state files may still contain the
    # historic English rule, which presumed an undersized code pool.
    replace(core, '    var knownLead: String { knownLeadText ?? (knownNoFix == true ? "No setting changes this"',
            '''    static func deckRuleReason(_ id: String) -> String? {
        switch id {
        case "swap-8gb-memory-kill-sure", "swap-8gb-memory-kill":
            return "3072 MB 交换文件可将部分数据暂存到磁盘，降低游戏的内存占用。"
        case "swap-8gb-memory-dialog":
            return "游戏提示内存不足。3072 MB 交换文件可将部分数据暂存到磁盘。"
        case "swap-8gb-more":
            return "启用交换文件后，游戏仍因内存不足退出。将交换文件增至 6144 MB 可能有帮助。"
        case "dock-steam-client-lacks-interface-adapter":
            return "游戏需要 SteamUtils011。请在「设置 › 更多 › Steam 客户端」选择 2026 年 11 月版并完成切换。此选择会影响其他 Steam 游戏，可在同一处切回。"
        case "steamworks-version-mismatch":
            return "Steam 客户端版本不匹配，游戏无法连接到 Steam。可在「设置 › 更多 › Steam 客户端」选择 2026 年 11 月版并完成切换。这会影响其他 Steam 游戏，可在同一处切回。"
        case "steamworks-interface-missing":
            return "游戏需要 SteamUtils011，成就或云存档可能无法使用。可在「设置 › 更多 › Steam 客户端」切换到 2026 年 11 月版。9 月版也支持此接口。切换会影响其他 Steam 游戏。"
        case "steamworks-interface-missing-box":
            return "游戏因缺少 SteamUtils011 而停止。可在「设置 › 更多 › Steam 客户端」切换到 2026 年 11 月版。9 月版也支持此接口。切换会影响其他 Steam 游戏。如果游戏提供 SteamOS/Linux 兼容启动方式，也可在「游戏选项」中搜索「Steam 启动选项」来选择它。"
        case "cpu-check-avx":
            return "游戏启动时提示需要 AVX。开启后，游戏可以检测到 AVX 和 AVX2 指令集。"
        case "doa4-rexruntime-avx-disabled":
            return "游戏启动时尝试使用 AVX 指令。当前未开启 AVX，可以只为这款游戏开启模拟。"
        case "fex-avx-on":
            return "日志记录了非法指令异常（0xC000001D）。当前未开启 AVX。可以尝试让 FEX 模拟 AVX 指令，运行速度可能下降。"
        case "avx-code-in-played-session":
            return "游戏继续运行，但依赖 AVX 的部分功能未能启动。如果需要这些功能，可在游戏设置中开启 AVX，运行速度可能下降。"
        case "wine12-avx-exception-state":
            return "64 位程序处理异常时丢失了部分 AVX 寄存器数据。若使用 Wine 12 且已开启 AVX，可尝试开启异常时保留 AVX 状态的选项。"
        case "totono-wow64-vex-instruction-rejected":
            return "32 位程序在执行 VEX 编码的指令时停止。游戏的 AVX 开关只影响 64 位程序，32 位转译仍需单独排查。"
        case "thread-stack-spill":
            return "有线程无法在游戏的地址范围内分配栈。可以尝试让系统为线程选择栈地址。"
        case "protection-layer-after-vendor-server":
            return "游戏启动时发生访问冲突（0xC0000005）。日志中有服务地址查询记录，无法据此判断联网或授权是否失败。暂未找到适用的自动修复。"
        case "dbgcore-forward-optin":
            return "游戏的崩溃报告程序需要 dbgcore.dll。下次将由 Wine 的 dbghelp.dll 处理报告，有助于排查原因，游戏仍可能崩溃。"
        case "unreal-wmfmedia-no-mfplay", "mfplay-dll-optin":
            return "游戏的媒体播放器需要 mfplay.dll。下次将为这款游戏加载 Wine 自带的播放组件。"
        case "app-dll-shadow-vcruntime":
            return "MSVCP140.dll 初始化失败，可能是两套 Visual C++ 运行库混用。下次将优先使用系统目录中的 vcruntime140.dll，保留游戏目录中的原文件。"
        case "app-dll-shadow-msvcr100":
            return "游戏的 Visual C++ 2010 运行库可能不匹配。下次将尝试一起使用 Wine 提供的 msvcr100.dll 和 msvcp100.dll。"
        case "app-dll-shadow-msvcrt-x86":
            return "游戏目录中的 msvcrt.dll 初始化失败。下次将尝试使用系统目录中的版本。"
        case "vcrt-arm64-marker", "vcrt-arm64-marker-current", "vcrt-arm64-marker-newest":
            return "启动程序正在检查 ARM64 版 Visual C++ 运行库。此选项仅调整游戏启动时的版本登记信息，运行库文件保持不变。"
        case "loader-lock-protector-deadlock":
            return "加载程序库时有多个线程等待同一把锁。可导出包含线程调用栈的诊断日志，排查持锁线程正在等待什么。"
        case "pool-split-second-region-miss":
            return "第二段代码区落在可用范围之外。下次启动会尝试重新分配，最多尝试三次。"
        case "pool-split-exhausted":
            return "加载期间 JIT 代码池已用满。下次将尝试分段分配，实际可用容量取决于启动时的地址布局。"
        case "x64-image-nocopy":
            return "加载 x64 模块时 JIT 代码池已用满。下次将尝试直接使用兼容的模块，减少重复占用。"
        case "anon-store-self-modifying-stub-optin":
            return "游戏更新代码后，转译缓存可能仍在使用旧版本。下次将尝试让相关缓存及时失效。"
        case "chromium-browser-version-dir":
            return "浏览器依赖版本目录中的 DLL，当前无法从该目录加载所需组件。"
        case "chromium-v8-flags-freeze-writecopy":
            return "启动器内置浏览器在初始化脚本引擎时，读取到的内存页属性与预期不符。下次将尝试兼容该属性。"
        case "chromium-top-window-reserve":
            return "内置浏览器请求连续 64 GB 虚拟地址，当前没有足够大的连续区域。下次将尝试较小的预留范围。"
        case "chromium-soft-pool-arena-collision":
            return "内置浏览器申请的连续虚拟地址与现有映射冲突，导致启动中断。"
        case "chromium-pool-reserve-half":
            return "内置浏览器仍无法预留连续 16 GB 虚拟地址。下次将尝试缩小预留范围。"
        case "chromium-small-map-reserve":
            return "当前安装可用的连续虚拟地址不足，内置浏览器无法启动。请检查安装自检中的地址空间权限。"
        case "eaapp-steam-launcher-rstrtmgr":
            return "Steam 启动的 EA 助手需要 Windows 重启管理器。下次会加载 Wine 的 RstrtMgr.dll。"
        case "ealauncher-origin-rstrtmgr":
            return "Origin 启动链接需要 Windows 重启管理器。下次会加载 Wine 的 RstrtMgr.dll。"
        case "eaapp-steam-launcher-no-scm":
            return "EA 后台服务需要 Windows 服务管理器。下次会在启动游戏前启动 Wine 的服务管理器。"
        case "eaapp-origin-stub-direct-start":
            return "EA 启动助手无法直接打开游戏。请在启动方式中选择通过 Steam 启动。"
        case "ea-launcher-handoff-helper-ended-session":
            return "游戏将启动请求交给 EA 助手后，会话提前结束。新版会留出时间等待助手处理。"
        case "eaapp-background-service-msi-dll":
            return "EA 后台服务需要 Windows Installer 和重启管理器。下次会同时加载 Wine 的 msi.dll、RstrtMgr.dll 和配套组件。"
        case "eaapp-desktop-libcef-dxva2":
            return "EA app 的内置浏览器需要 dxva2.dll。下次会同时加载它和 EA 后台服务所需的组件。"
        case "eaapp-desktop-cef-pools":
            return "EA app 内置浏览器的虚拟地址区域发生重叠。下次会尝试为每个内存池单独预留地址。"
        case "eaapp-installer-locale":
            return "EA 安装程序在当前语言环境下退出。下次会尝试使用英语环境。"
        case "eaapp-installer-msi-pipe-answer-lost":
            return "安装 EA app 时未收到 Windows Installer 的回复。下次会尝试保留等待处理的回复。"
        case "ea-launcher-jit-pool-exhausted-with-single-region":
            return "EA app 加载图形组件时用满了 JIT 代码池。分段分配可能有帮助，浏览器还需要独立的虚拟地址范围。"
        case "ea-launcher-jit-pool-exhausted-after-split-miss":
            return "第二段地址不可用，EA app 用满了剩余的 JIT 代码池。下次会尝试重新分配第二段。"
        case "ea-desktop-later-browser-reservations-refused":
            return "EA app 的内置浏览器未能预留后续的虚拟地址区域，游戏尚未启动。"
        case "ea-desktop-soft-pool-base-collision":
            return "EA app 内置浏览器预留的地址与现有映射冲突，游戏尚未启动。"
        case "ea-child-ntdll-image-placement-retry":
            return "EA 后台服务未能在所需范围加载 ntdll.dll。新版会在条件允许时尝试其他地址。"
        case "dock-ea-app-installer-skipped":
            return "上次 EA app 安装未完成。请按游戏详情页提示准备网页组件，然后在「首次安装」中选择下次重新运行。"
        case "dock-ea-installer-gecko-prompt":
            return "EA 安装程序需要 Wine Gecko 显示网页。请按提示下载网页组件后重试。"
        case "dock-ea-app-held-no-handler":
            return "EA app 尚未安装完成，无法打开启动链接。请先下载 Wine Gecko 网页组件，再启动游戏。"
        case "ubisoft-connect-depot-missing":
            return "缺少游戏附带的 Ubisoft Connect 文件。请在游戏详情页检查游戏文件。"
        case "ubisoft-launcher-wow-window-exhaustion":
            return "Ubisoft Connect 启动时没有可用的 32 位进程地址窗口。尚无法确定哪个助手占用了这些窗口。"
        case "ubisoft-uplayservice-poll-slots":
            return "Ubisoft Connect 的服务进程未能退出，占用了 32 位地址窗口，网页组件无法启动。可尝试恢复推荐设置。"
        case "ubisoft-cef-abort":
            return "Ubisoft Connect 的内置浏览器意外退出，游戏尚未启动。"
        case "ubisoft-launcher-protection-exit":
            return "Ubisoft Connect 在更新自身进程的内存时退出，游戏尚未启动。"
        case "ea-javelin-anti-cheat-refuses-wine":
            return "EA Javelin 反作弊组件不支持 Wine（E111000B）。这款游戏无法在当前环境中启动。"
        case "easy-anti-cheat-launch-error":
            return "Easy Anti-Cheat 报告启动失败，游戏未能正常启动。"
        case "easy-anti-cheat-client-exit":
            return "Easy Anti-Cheat 启动后，游戏在显示画面前退出。请查看游戏的官方兼容性说明。"
        case "easy-anti-cheat-launcher-error-window":
            return "Easy Anti-Cheat 在游戏启动前显示了错误提示，请查看该提示了解详情。"
        default: return nil
        }
    }
    // Baselines, normal play and inconclusive retries are also attempts.
    var deckTrialCountNote: String {
        let evaluated = Set(attempts.compactMap { trial in
            trial.kept != nil && !trial.lines.isEmpty ? trial.rule : nil
        })
        return evaluated.isEmpty ? "" : "（已验证 \\(evaluated.count) 条调优规则）"
    }
    var deckJITFailure: Bool { known == "jit-pool-exec-exhausted" }
    var deckKnownReason: String? {
        if deckJITFailure {
            return "有进程未能分配 JIT 代码缓冲区。该记录不一定来自游戏主进程。若游戏未能进入画面，请重开 GLaDiOS 并检查启动空间。"
        }
        switch known {
        case "dock-licence-list-timeout":
            return "Steam 未能及时确认这款游戏的许可。请检查网络连接，并核对当前账号的游戏库中是否有已安装的版本。"
        case "steam-cloud-save-transfer-paused-before-write":
            return "日志显示 Steam 云存档传输在写入前暂停。请检查同步状态，并保留本地存档。"
        case "exe-too-large-for-fixed-window", "exe-window-widened-below-intruder":
            return "这次启动时，游戏所需的连续地址范围不足。请从多任务界面关闭 GLaDiOS，重新打开后检查启动空间。调大内存上限无效。"
        case "exe-window-not-held":
            return "游戏需要的固定地址范围未能保留。请完全关闭 GLaDiOS，再重新打开并检查启动空间。"
        default: break
        }
        return known.flatMap(Self.deckRuleReason) ?? knownReason
    }
    var deckKnownLead: String? {
        switch known {
        case "protection-layer-after-vendor-server": return "启动时发生访问冲突"
        case "jit-pool-exec-exhausted": return "JIT 分配提示"
        case "dock-licence-list-timeout": return "Steam 启动检查超时"
        case "dock-steam-client-lacks-interface-adapter", "steamworks-version-mismatch",
             "steamworks-interface-missing", "steamworks-interface-missing-box":
            return "需要较新的 Steam 客户端"
        case "exe-too-large-for-fixed-window", "exe-window-widened-below-intruder", "exe-window-not-held":
            return "固定地址不足"
        default:
            guard let known, Self.deckRuleReason(known) != nil else { return nil }
            return known.hasPrefix("ubisoft-") ? "Ubisoft Connect 启动提示" : "启动提示"
        }
    }
    var knownLead: String { deckKnownLead ?? knownLeadText ?? (knownNoFix == true ? "暂无适用的自动修复"''')
    replace(core, r'        var text = "\(knownLead): \(knownReason ?? known ?? "")"',
            r'        var text = "\(knownLead)。\(deckKnownReason ?? known ?? "")"')
    replace('Library', r'''        let kind = status == 0xC0000005 ? " (access violation)" : status == 0xC0000017 ? " (not enough memory)"
            : status == 0xC0000135 ? " (a file the game needs was not found)"
            : status == DockGameEndRules.abortStatus ? " (the game stopped itself: a crash or an abort)" : ""
        return "The game quit with Windows error 0x\(String(status, radix: 16, uppercase: true))\(kind). To report the problem, export the diagnostic log."''',
            r'''        let kind: String
        switch status {
        case 0xC0000005: kind = "（访问冲突）"
        case 0xC0000017: kind = "（内存不足）"
        case 0xC0000018: kind = "（地址冲突）"
        case 0xC000001D: kind = "（非法指令）"
        case 0xC0000096: kind = "（特权指令异常）"
        case 0xC0000135: kind = "（缺少游戏所需的动态链接库）"
        case DockGameEndRules.abortStatus: kind = "（游戏异常中止）"
        default: kind = ""
        }
        return "游戏已退出，Windows 错误代码为 0x\(String(status, radix: 16, uppercase: true))\(kind)。可导出诊断日志以便排查。"''')
    replace(core, r' Build \(fixed) fixed this crash, yet build \(ran) still showed it: export the report to send it.',
            r' 此问题在版本 \(fixed) 中修复过，但在版本 \(ran) 中再次出现。可导出报告以便排查。')
    replace('BCDGamePageLive', r'\(state.knownLead)（\(state.knownReason ?? state.known ?? "已知问题")）',
            r'\(state.knownLead)（\(state.deckKnownReason ?? state.known ?? "已知问题")）')
    replace('AutoTune', '            if let lead = state.knownLeadText, let first = lead.first',
            r'''            if state.deckJITFailure { return "《\(title)》出现 JIT 分配提示" }
            if let lead = state.deckKnownLead { return "《\(title)》\(lead)" }
            if let lead = state.knownLeadText, let first = lead.first''')
