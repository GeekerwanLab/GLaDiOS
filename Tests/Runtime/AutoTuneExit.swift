// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main
enum ExitChecks {
    static func main() throws {
        let legacy = Data(#"{"sawProcess":true,"quitRequested":true,"presents":46792,"seconds":1049,"killed":false}"#.utf8)
        var end = try JSONDecoder().decode(AutoTuneSessionEnd.self, from: legacy)
        let rules = AutoTuneRules.load(builtIn: AutoTuneBuiltInRules.json, override: nil)
        let signals = AutoTuneEngine.signals(rules)
        // A signal split between FileHandle reads and a final line without a
        // newline must both survive the scanner's per-chunk autorelease pool.
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let marker = "split-evidence"
            let probes = [AutoTuneSignal(has: [marker])]
            let prefix = String(repeating: "x", count: AutoTuneLogScanner.chunk - 7) + "\n"
            let payload = Data((prefix + marker + "\n" + marker).utf8)
            try payload.write(to: url)
            let scanned = AutoTuneLogScanner.scan(url, signals: probes)!
            precondition(scanned.lineCount == 3 && scanned.counts == [2] && scanned.firstLine == [2])
            let receipt = AutoTuneLogScanner.scan(url, signals: probes, receipts: 0..<1)!
            precondition(receipt.counts == scanned.counts && receipt.evidence.isEmpty && !scanned.evidence.isEmpty)
            try Data().write(to: url)
            let empty = AutoTuneLogScanner.scan(url, signals: probes)!
            precondition(empty.lineCount == 0 && empty.counts == [0])
            try FileManager.default.removeItem(at: url)
            precondition(AutoTuneLogScanner.scan(url, signals: probes) == nil)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            precondition(AutoTuneLogScanner.scan(url, signals: probes) == nil)
        }
        let early = """
        [dock-launch] start
        [dock-report] launch-game-running=1
        [launch-view] dismissed reason=game-window
        detach-wait: presents=1
        [code-buffer] EXEC ALLOC FAILED even at 1 MiB
        Unhandled exception
        [Wine] FATAL: test
        [Wine] FATAL: test
        detach-wait: presents=529
        detach-wait: presents=1200
        """
        let close = "[frontend] graceful close requested"
        func scan(_ text: String, pairs: Bool = true) -> AutoTuneLogScanner {
            let scanner = AutoTuneLogScanner(signals: signals, pairFilter: pairs)
            for line in text.split(separator: "\n") {
                let data = Data((line + "\n").utf8)
                scanner.feed(data.prefix(7))
                scanner.feed(data.dropFirst(7))
            }
            scanner.finish()
            return scanner
        }
        func report(_ x: AutoTuneLogScanner) -> AutoTuneReport {
            AutoTuneEngine.report(end, x, rules: rules, signals: signals)
        }
        let pre = early + "\ndetach-wait: presents=22603\n"
        let post = "\n\(close)\ndetach-wait: presents=23622\n"
        let scanner = scan(pre + post)
        var f = scanner.facts
        precondition(f.deckExecAt == 1 && f.deckEarlyEvidence == 3 && f.deckPresentsAtClose == 22603)
        precondition(end.deckRecoveredBeforeClose(f))
        let r = report(scanner)
        precondition(r.outcome == "quit" && !r.matched.contains("jit-pool-exec-exhausted"))
        do {
            var trial = AutoTuneAttempt(date: Date(), lines: [], outcome: "crashed",
                                        stage: 2, seconds: 42, presents: 0)
            var prior = AutoTuneState()
            prior.status = "stuck"
            prior.fingerprint = "same"
            prior.attempts = Array(repeating: trial, count: 267)
            precondition(prior.deckTrialCountNote.isEmpty)
            var failure = r
            failure.outcome = "crashed"
            failure.stage = 2
            failure.matched = []
            failure.dialogs = []
            var exit = end
            exit.quitRequested = false
            exit.crashStatus = 0xc0000096
            func repeated(_ state: AutoTuneState) -> Bool {
                exit.deckRepeatedNoFix(failure, before: prior, after: state)
            }
            precondition(!repeated(prior))
            exit.deckWillReportCrash = true
            precondition(repeated(prior))
            var changed = prior
            changed.fingerprint = "updated"
            precondition(!repeated(changed))
            changed = prior
            changed.candidate = ["value = 1"]
            precondition(!repeated(changed))
            failure.matched = ["new-rule"]
            precondition(!repeated(prior))
            failure.matched = []
            failure.stage = 4
            precondition(!repeated(prior))
            trial.lines = ["value = 1"]
            trial.rule = "example"
            prior.attempts.append(trial)
            precondition(prior.deckTrialCountNote.isEmpty)
            trial.kept = false
            prior.attempts += [trial, trial]
            precondition(prior.deckTrialCountNote == deckText("（已验证 1 条调优规则）", " (rules checked: 1)"))
            trial.kept = true
            trial.rule = "another"
            prior.attempts.append(trial)
            precondition(prior.deckTrialCountNote == deckText("（已验证 2 条调优规则）", " (rules checked: 2)"))
        }
        var known = AutoTuneState()
        known.status = "known"
        known.kept = ["previous"]
        let next = AutoTuneEngine.advance(known, report: r, rules: rules, userKeys: [],
                                          fingerprint: "check", log: nil)
        precondition(next.kept == known.kept && next.status == "found" && next.candidate == nil)
        let other = scan(early + "\ndetach-wait: presents=40880\n\(close)\ndetach-wait: presents=45893\n", pairs: false)
        precondition(report(other).outcome == "quit")
        for t in [pre + "[code-buffer] EXEC ALLOC FAILED even at 1 MiB" + post,
                  pre + "Unhandled exception" + post,
                  pre + post + "Unhandled exception\n",
                  pre + "Device error at frame 2048" + post,
                  early + post, early + "\n\(close)\n" + pre + post,
                  (pre + post).replacingOccurrences(of: "presents=1200", with: "presents=4"),
                  (pre + post).replacingOccurrences(of: "game-window", with: "other"),
                  (pre + post).replacingOccurrences(of: "[code-buffer]", with: "[unrelated]")] {
            let sample = scan(t)
            precondition(!end.deckRecoveredBeforeClose(sample.facts))
            precondition(report(sample).outcome == "crashed")
        }
        precondition(report(scan(early + post)).matched.contains("jit-pool-exec-exhausted"))
        let fault = "[bcd] library launch Example.exe avx=0\n" +
            pre.replacingOccurrences(of: "[code-buffer] EXEC ALLOC FAILED even at 1 MiB\nUnhandled exception",
                                     with: "Unhandled exception code c000001d")
        for pairs in [true, false] {
            let recovered = scan(fault + post, pairs: pairs)
            precondition(recovered.facts.deckIllegalAt == 1 && recovered.facts.deckExecAt == nil)
            precondition(end.deckRecoveredBeforeClose(recovered.facts))
            let result = report(recovered)
            precondition(result.outcome == "quit" && !result.matched.contains("fex-avx-on"))
            var ended = end
            ended.quitRequested = false
            precondition(!ended.deckRecoveredBeforeClose(recovered.facts))
            ended = end
            ended.crashStatus = 0xc000001d
            precondition(!ended.deckRecoveredBeforeClose(recovered.facts))
            let failed = scan(fault.components(separatedBy: "detach-wait: presents=529")[0] + post, pairs: pairs)
            precondition(report(failed).outcome == "crashed" && report(failed).matched.contains("fex-avx-on"))
            for invalid in [fault.replacingOccurrences(of: "c000001d", with: "c0000005") + post,
                            fault.replacingOccurrences(of: "presents=1\n", with: "presents=2\n") + post,
                            fault.replacingOccurrences(of: "[Wine] FATAL: test\n", with: "") + post,
                            fault + "Unhandled exception code c000001d\n" + post,
                            fault + post + "[Wine] FATAL: test\n",
                            fault.replacingOccurrences(of: "presents=22603", with: "presents=5999") + post] {
                let sample = scan(invalid, pairs: pairs)
                precondition(!end.deckRecoveredBeforeClose(sample.facts))
                precondition(report(sample).outcome == "crashed")
            }
        }
        let encoded = try JSONEncoder().encode(end)
        let restored = try JSONDecoder().decode(AutoTuneSessionEnd.self, from: encoded)
        precondition(restored.deckRecoveredBeforeClose(f))
        func reject(_ edit: (inout AutoTuneSessionEnd, inout AutoTuneLogFacts) -> Void) {
            var e = end, g = f
            edit(&e, &g)
            precondition(!e.deckRecoveredBeforeClose(g) && !e.deckStoppedBeforePlay(g))
        }
        reject { _, g in g.deckPresentsAtClose = 5999 }
        reject { e, _ in e.crashStatus = 0xc0000096 }
        reject { e, _ in e.quitRequested = false }
        reject { e, _ in e.sawProcess = false }
        reject { e, _ in e.killed = true }
        reject { e, _ in e.userSaid = "froze" }
        reject { _, g in g.runtimeErrorDialog = true }
        reject { _, g in g.closedBeforePicture = true }
        reject { _, g in g.gpuErrors = 1 }
        reject { _, g in g.exitStatus = 1 }
        reject { _, g in g.spinFreezeAtQuit = true }
        reject { _, g in g.lockFreezeAtQuit = true }
        reject { _, g in g.dialogs = ["error"] }
        reject { _, g in g.launcherErrorBeforeQuit = true }
        reject { _, g in g.deckExecAt = 600 }
        reject { _, g in g.dockGameRunning = false }
        // Cancel on the sign-in screen only. A race with the first frame
        // must fall through to the normal session classifier.
        f = AutoTuneLogFacts()
        end = AutoTuneSessionEnd(quitRequested: true, presents: 0, deckCancelledLogin: true)
        precondition(end.deckStoppedBeforePlay(f))
        reject { e, _ in e.deckCancelledLogin = nil }
        reject { _, g in g.unhandled = 1 }
        reject { e, _ in e.quitRequested = false }
        reject { e, _ in e.presents = 1 }
        reject { _, g in g.frameSeen = true }
        reject { _, g in g.presentsLogged = 1 }
        reject { _, g in g.dockGameRunning = true }

        // Placement is reported by the library. Keep real window fixes eligible.
        end = AutoTuneSessionEnd(sawProcess: false, presents: 0, seconds: 1)
        let noPlacement = """
        [pool-split] ml1036 pair failed
        BAD POOL placement for the 280MB fallback
        BAD POOL: no valid placement after retries. The game is not started
        JIT pool allocation FAILED — not starting Wine.
        """
        for pairs in [true, false] {
            let refused = scan(noPlacement, pairs: pairs)
            let verdict = report(refused)
            precondition(end.deckUnmatchedPoolFailure(refused.facts, report: verdict))
            let fixable = scan("BAD POOL placement swallows the 0x140000000 executable window\n" + noPlacement,
                               pairs: pairs)
            let fix = report(fixable)
            precondition(fix.matched.contains("bad-pool-window-not-held"))
            precondition(!end.deckUnmatchedPoolFailure(fixable.facts, report: fix))
            var started = end
            started.sawProcess = true
            precondition(!started.deckUnmatchedPoolFailure(refused.facts, report: verdict))
            for signal in ["Unhandled exception", "detach-wait: presents=1", "[dock-report] launch-game-running=1"] {
                let later = scan(noPlacement + "\n" + signal, pairs: pairs)
                precondition(!end.deckUnmatchedPoolFailure(later.facts, report: verdict))
            }
        }
        if CommandLine.arguments.contains("--rdr2-runtime") {
            // Other HTTPS connections can time out after the crash host was refused locally.
            end = AutoTuneSessionEnd(crashStatus: 1, presents: 0, seconds: 190)
            for pairs in [true, false] {
                let hint = "steam-crash-upload-blocked-slow-start"
                let begin = #"[dns] madeira-bcd begin #1 "crash.steampowered.com" "443""#
                let refusal = #"[dns] madeira-bcd refused #1 "crash.steampowered.com" = EAI_NONAME"#
                let timeout = "[srv-conn-done] dport=443 event=|HUP err=60"
                func hits(_ lines: [String]) -> [String] {
                    report(scan((["[dock-launch] start"] + lines).joined(separator: "\n"), pairs: pairs)).matched
                }
                let refused = [begin, refusal] + [begin, refusal].map { $0.replacingOccurrences(of: "#1", with: "#2") }
                precondition(!hits(refused + [timeout, timeout]).contains(hint))
                precondition(hits([begin, timeout, timeout]).contains(hint))
                precondition(!hits([begin, timeout]).contains(hint))
                let other = refusal.replacingOccurrences(of: ".com", with: ".com.example")
                precondition(hits([begin, other, timeout, timeout]).contains(hint))
                precondition(hits([begin, "[srv-conn] owner=1 dport=443 nb=0"]).contains("steam-crash-host-connect-stall"))
            }
        }
        // On a slow connection Dock can end before creating the game. Its
        // library message already offers a retry. Don't consume a trial.
        let timeout = """
        [dock-launch] start
        [dock-report] session-auth-test-result=34
        [dock-game-end] the host reported the launch failed (code 34) and no game process ran: ending the session
        """
        end = AutoTuneSessionEnd(crashStatus: 34, presents: 0, seconds: 110, deckWillReportDockFailure: true)
        for pairs in [true, false] {
            let s = scan(timeout, pairs: pairs)
            let matches = report(s).matched
            precondition(end.deckReportedSteamTimeout(s.facts, matches: matches), "\(matches)")
            var e = end
            e.deckWillReportDockFailure = nil
            precondition(!e.deckReportedSteamTimeout(s.facts, matches: matches))
            e = end
            e.crashStatus = 0xc0000005
            precondition(!e.deckReportedSteamTimeout(s.facts, matches: matches))
            precondition(!end.deckReportedSteamTimeout(s.facts, matches: matches + ["another-failure"]))
            precondition(!end.deckReportedSteamTimeout(s.facts, matches: []))
            for late in ["[dock-report] launch-game-running=1", "[dock-report] launch-game-ended=1",
                         "[launch-view] dismissed reason=game-window", "detach-wait: presents=1",
                         "Unhandled exception"] {
                let changed = scan(timeout + "\n" + late, pairs: pairs)
                precondition(!end.deckReportedSteamTimeout(changed.facts, matches: matches), late)
            }
        }

        // An offline retry which already has a library explanation should
        // leave tuning alone. Keep other evidence and manual exits visible.
        let offline = """
        [dock-launch] start
        [dock-report] session-offline-fallback=1
        [dock-report] launch-game-running=1
        [dock-report] launch-game-ended=1
        [exit-report] the game closed by itself before it showed a picture
        """
        end = AutoTuneSessionEnd(presents: 0, seconds: 40, deckWillReportOfflineExit: true)
        for pairs in [true, false] {
            let s = scan(offline, pairs: pairs)
            var result = report(s)
            precondition(end.deckReportedOfflineExit(s.facts, report: result))
            var incomplete = s.facts
            incomplete.closedBeforePicture = false
            precondition(!end.deckReportedOfflineExit(incomplete, report: result))
            incomplete = s.facts
            incomplete.dockGameEnded = false
            precondition(!end.deckReportedOfflineExit(incomplete, report: result))
            var other = end
            other.deckWillReportOfflineExit = nil
            precondition(!other.deckReportedOfflineExit(s.facts, report: result))
            other = end
            other.quitRequested = true
            precondition(!other.deckReportedOfflineExit(s.facts, report: result))
            other = end
            other.crashStatus = 0xc0000005
            precondition(!other.deckReportedOfflineExit(s.facts, report: result))
            for line in ["[launch-view] dismissed reason=game-window", "detach-wait: presents=1",
                         "Unhandled exception"] {
                let changed = scan(offline + "\n" + line, pairs: pairs)
                precondition(!end.deckReportedOfflineExit(changed.facts, report: result), line)
            }
            result.matched = ["another-failure"]
            precondition(!end.deckReportedOfflineExit(s.facts, report: result))
        }

        // A splash window and a long detach wait can reach stage 5 without
        // rendering. Distinguish a translated Steam error from a warning in
        // a launcher that actually draws. Both scanner variants see chunks.
        let adapter = "dock-steam-client-lacks-interface-adapter"
        let warning = #"OutputDebugStringA: "Missing interface adapter for SteamUtils011 .""#
        let caption = #"[win-name] #49 hwnd=0x8 class='Static' text="????? SteamAPI????? Steam ??????????????????????" rev=ml853"#
        let launch = "[dock-launch] start\n[dock-report] launch-game-running=1\n[launch-view] dismissed reason=game-window"
        let failed = "\(launch)\n\(warning)\n\(caption)\ndetach-wait: presents=0\n\(close)"
        end = AutoTuneSessionEnd(sawProcess: true, quitRequested: true, presents: 0, seconds: 542)
        let forced = "[force-end] player ended the game 82 s after Close: 2 running"
        let stalled = "\(launch)\ndetach-wait: presents=0\n\(close)\n\(forced)"
        for pairs in [true, false] {
            let actual = scan(stalled, pairs: pairs)
            precondition(end.deckUnansweredClose(actual.facts))
            precondition(report(actual).outcome == "inconclusive" && !report(actual).played)
            precondition(report(scan(stalled + "\nUnhandled exception\n", pairs: pairs)).outcome == "crashed")
            for other in [stalled.replacingOccurrences(of: forced, with: "[force-end] the game is still up"),
                          stalled.replacingOccurrences(of: close, with: ""),
                          stalled.replacingOccurrences(of: "[dock-launch]", with: "[other]"),
                          stalled + "\n[bcd] library launch game\n" + launch + "\n" + close] {
                precondition(!end.deckUnansweredClose(scan(other, pairs: pairs).facts), other)
            }

            // A black loading screen can deliver 60 fps indefinitely. Both
            // sustained presents and a stalled first frame reached stage 5.
            let one = "\ndetach-wait: presents=1"
            let flat = launch + one + one + one
            let stop = "\n" + close + one + "\n" + forced
            let busy = launch + "\ndetach-wait: presents=12800\n" + close +
                "\ndetach-wait: presents=15800\n" + forced + "\ndetach-wait: presents=16200"
            for text in [flat + stop, flat + stop + "\ndetach-wait: presents=2",
                         flat + "\n" + close + one + one + stop, busy, pre + post + forced] {
                end.presents = text == busy ? 16200 : 1
                let sample = scan(text, pairs: pairs)
                precondition(end.deckUnansweredClose(sample.facts))
                precondition(report(sample).outcome == "inconclusive" && !report(sample).played)
                precondition(report(scan(text + "\nUnhandled exception\n", pairs: pairs)).outcome == "crashed")
            }
            end.presents = 16200
            let responsive = busy.replacingOccurrences(of: forced, with: "")
            precondition(report(scan(responsive, pairs: pairs)).outcome == "quit")
            let closed = scan(busy, pairs: pairs)
            end.userSaid = "i-closed"
            precondition(!end.deckUnansweredClose(closed.facts))
            end.userSaid = nil
            end.presents = 0
        }
        for pairs in [true, false] {
            let sample = scan(failed, pairs: pairs)
            let log = report(sample)
            precondition(log.outcome == "exited-early" && log.matched.first == adapter && log.dialogs.isEmpty)
            for t in [failed.replacingOccurrences(of: caption, with: ""),
                      failed.replacingOccurrences(of: warning, with: ""),
                      failed.replacingOccurrences(of: "Static", with: "Edit"),
                      failed.replacingOccurrences(of: "SteamAPI", with: "Steam"),
                      failed.replacingOccurrences(of: "[dock-launch]", with: "[other]"),
                      failed.replacingOccurrences(of: caption, with: "[bcd] library launch game\n" + caption),
                      failed.replacingOccurrences(of: caption, with: close + "\n" + caption),
                      failed.replacingOccurrences(of: "presents=0", with: "presents=1"),
                      failed.replacingOccurrences(of: "detach-wait: presents=0", with: ""),
                      failed + "\nGame is presenting (#1"] {
                let other = scan(t, pairs: pairs)
                precondition(!end.deckSteamInitFailed(other.facts) && !report(other).matched.contains(adapter))
            }
            var e = end
            e.presents = 1
            precondition(!e.deckSteamInitFailed(sample.facts))
            e = end
            e.crashStatus = 0xc0000005
            precondition(!e.deckSteamInitFailed(sample.facts))
            e = end
            e.killed = true
            precondition(!e.deckSteamInitFailed(sample.facts))
        }

        // Even persisted English rule text from earlier builds is handled.
        precondition(AutoTuneState.deckRuleReason("dbgcore-forward-optin")?.contains(deckText("仍可能崩溃", "may still crash")) == true)
        precondition(AutoTuneState.deckRuleReason("unreal-wmfmedia-no-mfplay")?.contains(deckText("播放组件", "playback component")) == true)
        precondition(AutoTuneState.deckRuleReason("app-dll-shadow-vcruntime")?.contains(deckText("保留游戏目录", "game’s copy intact")) == true)
        precondition(AutoTuneState.deckRuleReason("vcrt-arm64-marker")?.contains(deckText("运行库文件保持不变", "runtime files untouched")) == true)
        // Select the explanation in the active interface language, even for cached advice.
        for (id, size) in [("swap-8gb-memory-kill-sure", "3072"), ("swap-8gb-memory-kill", "3072"),
                           ("swap-8gb-memory-dialog", "3072"), ("swap-8gb-more", "6144")] {
            var cached = AutoTuneState()
            cached.known = id
            cached.knownReason = "Legacy English swap advice"
            guard let reason = AutoTuneState.deckRuleReason(id) else { fatalError(id) }
            precondition(reason.contains(size + " MB") && reason.contains(deckText("交换文件", "swap file")), id)
            precondition(cached.knownAdvice.contains(reason) && !cached.knownAdvice.contains("Legacy English"), id)
        }
        precondition(AutoTuneState.deckRuleReason("other") == nil)
        var state = AutoTuneState()
        state.known = "jit-pool-exec-exhausted"
        state.knownNoFix = true
        state.knownReason = "BCD ran out of executable (JIT) memory"
        state.knownLeadText = "No setting changes this"
        precondition(state.knownAdvice.contains("JIT") && !state.knownAdvice.contains("BCD"))
        precondition(!state.knownAdvice.contains("No setting"))
        state.knownLeadText = nil
        state.known = "dock-licence-list-timeout"
        var offer = AutoTuneOffer(title: "Test 游戏", windowsPath: "test.exe", report: report(scanner), state: state)
        offer.state.status = "known"
        precondition(offer.headline == deckText("《Test 游戏》Steam 启动检查超时", "Test 游戏: Steam launch check timed out"))
        offer.state.known = "custom-test-rule"
        offer.state.knownLeadText = "Some advice"
        precondition(offer.headline == deckText("《Test 游戏》Some advice", "Test 游戏: some advice"))
        precondition(state.knownLead == deckText("Steam 启动检查超时", "Steam launch check timed out") && state.knownAdvice.contains(deckText("当前账号", "this account")))
        precondition(!state.knownAdvice.contains(deckText("完成登录或返回", "finish signing in or return")))
        for (rule, description) in [("dock-licence-list-timeout", deckText("已安装的版本", "installed edition")),
                                    ("app-dll-shadow-vcruntime", deckText("系统目录", "system vcruntime140.dll")),
                                    ("loader-lock-protector-deadlock", deckText("调用栈", "thread stacks")),
                                    ("steam-cloud-save-transfer-paused-before-write", deckText("写入前", "before writing")),
                                    ("exe-window-not-held", deckText("固定地址", "fixed address"))] {
            state.known = rule
            precondition(state.knownAdvice.contains(description) && !state.knownAdvice.contains("BCD"))
        }
        state.knownLeadText = "Choose a newer Steam client in Settings > BCD Dock"
        for id in [adapter, "steamworks-version-mismatch", "steamworks-interface-missing", "steamworks-interface-missing-box"] {
            state.known = id
            let path = deckText("设置 › 更多 › Steam 客户端", "Settings › More › Steam Client")
            precondition(state.knownAdvice.contains(path) && !state.knownAdvice.contains("BCD Dock"))
            precondition(AutoTuneState.deckRuleReason(id)?.contains(path) == true)
        }
        for (id, detail) in [(adapter, "SteamUtils011"), ("exe-too-large-for-fixed-window", deckText("连续地址", "contiguous address space")),
                             ("exe-window-widened-below-intruder", deckText("连续地址", "contiguous address space"))] {
            state.known = id
            precondition(state.knownAdvice.contains(detail) && !state.knownAdvice.contains("BCD"))
        }
        state.knownLeadText = nil
        state.known = "other"
        state.knownReason = "保留其他规则"
        precondition(state.knownAdvice.contains("保留其他规则"))
        let launchers = ["eaapp-", "ea-", "ealauncher-", "dock-ea-", "easy-anti-cheat-",
                         "ubisoft-", "chromium-"]
        let families = rules.map(\.id).filter { id in launchers.contains(where: id.hasPrefix) }
        precondition(families.contains("ubisoft-cef-abort") && families.contains("eaapp-desktop-cef-pools"))
        state.knownLeadText = "Legacy BCD advice"
        state.knownReason = "BCD cached an old English message"
        state.known = "protection-layer-after-vendor-server"
        precondition(state.knownLead == deckText("启动时发生访问冲突", "Access violation at launch"))
        precondition(state.knownAdvice.contains("0xC0000005") && state.knownAdvice.contains(deckText("无法据此判断", "doesn’t establish")))
        precondition(!state.knownAdvice.contains("BCD"))
        precondition(AutoTuneState.deckRuleReason("fex-avx-on")?.contains("0xC000001D") == true)
        for id in families + ["pool-split-exhausted", "x64-image-nocopy", "anon-store-self-modifying-stub-optin",
                              "cpu-check-avx", "doa4-rexruntime-avx-disabled", "fex-avx-on", "avx-code-in-played-session",
                              "wine12-avx-exception-state", "totono-wow64-vex-instruction-rejected", "thread-stack-spill"] {
            state.known = id
            guard let localized = AutoTuneState.deckRuleReason(id) else { fatalError(id) }
            let hasChinese = localized.range(of: "[一-龥]", options: .regularExpression) != nil
            precondition(!localized.isEmpty && hasChinese == DeckLanguage.isChinese, id)
            precondition(state.knownAdvice.contains(localized) && !state.knownAdvice.contains("BCD"), id)
        }
        state.known = "user-supplied-rule"
        precondition(state.knownAdvice.contains("Legacy BCD advice") && state.knownAdvice.contains("BCD cached"))
        state.known = "steamworks-interface-missing"
        let originalLead = "Choose a newer Steam client in Settings > BCD Dock"
        precondition(state.deckCachedCopy(originalLead) == "Choose a newer Steam client in Settings > GLaDiOS Dock")
        precondition(state.deckCachedCopy("My BCD notes") == "My BCD notes")
        state.known = "user-supplied-rule"
        precondition(state.deckCachedCopy(originalLead) == originalLead)
        print("PASS manual session ends, crash precedence and stored advice")
    }
}
