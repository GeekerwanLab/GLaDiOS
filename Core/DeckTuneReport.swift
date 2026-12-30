// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension DeckTuneSample {
    func difference(from other: Self) -> String? {
        guard exclusion == nil, other.exclusion == nil, source == other.source,
              let low, let before = other.low else { return nil }
        return String(format: deckText("平均 %+.1f%% · 低帧 %+.1f%%", "Average %+.1f%% · 1%% low %+.1f%%"),
                      (fps / other.fps - 1) * 100, (low / before - 1) * 100)
    }

    var rates: String {
        guard frames >= 2, seconds > 0 else { return deckText("没有足够的原生帧数据", "Not enough native frame data") }
        let tail = low.map { String(format: "%.1f", $0) } ?? "—"
        return String(format: deckText("平均 %.1f FPS", "Average %.1f FPS"), fps) + deckText(" · 低帧 \(tail) FPS", " · 1% low \(tail) FPS")
    }

    var measurements: [String] {
        var lines = [deckText("\(source.title) · \(String(format: "%.1f", seconds)) 秒有效画面 · \(frames) 个原生帧间隔",
                "\(source.title) · \(String(format: "%.1f", seconds)) s active · Native frame intervals: \(frames)"),
                     rates + (low01.map { String(format: deckText(" · 0.1%% 低帧 %.1f FPS", " · 0.1%% low %.1f FPS"), $0) } ?? "")]
        if frames >= 100 && p99 > 0 {
            lines.append(String(format: deckText("P99 %.1f ms · 最长 %.1f ms", "P99 %.1f ms · Longest %.1f ms"), p99, worst))
        }
        lines.append(String(format: deckText("长停顿 %llu 次，共 %.1f 秒 · 生成帧 %llu", "Long pauses: %llu (%.1f s) · Generated frames: %llu"), stalls, stallSeconds, generated))
        if let gpu { lines.append(String(format: deckText("GPU 忙碌 %.0f%%", "GPU busy %.0f%%"), gpu)) }
        if let busiestCore { lines.append(String(format: deckText("最忙线程占单核 %.0f%%", "Busiest thread: %.0f%% of one core"), busiestCore)) }
        if let peakMB {
            lines.append(deckText("进程峰值 \(peakMB) MB", "Peak memory \(peakMB) MB") + (limitMB.map { deckText(" · 上限约 \($0) MB", " · Approx. limit \($0) MB") } ?? ""))
        }
        lines.append(deckText("最高温度等级 · \(heat)", "Peak thermal state · \(heat)") + (lowPower ? deckText(" · 曾开启低电量模式", " · Low Power Mode used") : "") +
                     (cap.map { deckText(" · 帧率上限 \($0)", " · FPS cap \($0)") } ?? ""))
        return lines
    }
}

extension DeckTuneEvent {
    /// Manual comparisons can span changed settings and never feed into
    /// automated scoring, ranking or future launches.
    func comparing(to earlier: Self) -> String? {
        guard id != earlier.id, let sample, let prior = earlier.sample else { return nil }
        guard let delta = sample.difference(from: prior) else {
            return deckText("采样方式不同或样本无效，请按相同方式重测。",
                    "Sampling methods differ or a sample is invalid. Retest using the same method.")
        }
        var lines = [delta, String(format: deckText("P99 %+.1f ms · 长停顿 %+.1f 秒", "P99 %+.1f ms · Long pauses %+.1f s"),
                                   sample.p99 - prior.p99, sample.stallSeconds - prior.stallSeconds)]
        if let current = sample.peakMB, let previous = prior.peakMB {
            lines.append(String(format: deckText("峰值内存 %+.0f MB", "Peak memory %+.0f MB"), Double(current) - Double(previous)))
        }
        if api != earlier.api || resolution != earlier.resolution || sample.cap != prior.cap ||
            (sample.generated > 0) != (prior.generated > 0) || sample.thermal != prior.thermal {
            lines.append(deckText("图形路径、显示设置或温度不同，差异仅供参考。",
                    "Graphics path, display settings or temperature differed. For reference only."))
        }
        return lines.joined(separator: "\n")
    }

    var summary: String {
        var lines = ["\(title) · \(result.title)"]
        if let sample { lines.append(sample.rates) }
        if let delta { lines.append(delta) }
        lines.append(displayReason)
        return lines.joined(separator: "\n")
    }
}

extension DeckTuneSearch {
    func headline(for translator: String? = nil) -> String {
        if activeRun != nil { return deckText("等待运行结果", "Waiting for results") }
        if !enabled { return deckText("仅记录", "Recording only") }
        if needsBaseline(for: translator) { return deckText("等待新基准", "Waiting for a new baseline") }
        if let fex { return fex.winner == nil ? deckText("手选 FEX 实验", "Manual FEX test") : deckText("已保留 FEX 设置", "FEX settings kept") }
        if reference == nil { return deckText("等待基准", "Waiting for baseline") }
        if hold { return deckText("已暂停探索", "Testing paused") }
        if capped { return deckText("接近帧率上限", "Near FPS cap") }
        if next == nil { return deckText("自动探索完成", "Automatic testing complete") }
        if confirmation != nil { return deckText("等待复测", "Waiting for retest") }
        return deckText("探索中", "Testing")
    }

    func nextStep(ask: Bool, translator: String? = nil) -> String {
        if activeRun != nil { return deckText("本次分析完成后再决定下一项。", "The next test will be chosen after analysis.") }
        if !enabled { return deckText("记录帧率与卡顿，暂不加载性能设置。开启后每次启动只试一项。",
                "Recording FPS and stutters without applying performance settings. Turn on tuning to test one change per launch.") }
        if needsBaseline(for: translator) {
            return deckText("请先启动游戏，用当前转译器测一次新基准，再选择或确认试验。",
                            "Run the game to measure a new baseline with this translator before choosing or confirming a test.")
        }
        if let fex { return fex.nextStep }
        if reference == nil {
            return source == .scene ? deckText("进入同一游戏场景，打开游戏菜单，点「开始场景采样」。",
                    "Return to the same scene, open the game menu and select Start Scene Sample.") : deckText("先按原设置游玩至少 45 秒并正常退出，作为比较基准。",
                    "Play with original settings for at least 45 seconds, then exit normally to set a baseline.")
        }
        if hold { return kept.isEmpty ? deckText("下次使用原配置。", "The next run will use original settings.") : deckText("仅加载已验证的设置。", "Only verified settings will be applied.") }
        if capped { return deckText("已接近帧率上限。请在「显示」中提高上限，或选择「稳帧优先」。",
                "Near the FPS cap. Raise it in Display or choose Steadier FPS.") }
        guard let next else {
            return kept.isEmpty ? deckText("自动探索已完成，继续使用原配置。",
                    "Automatic testing is complete. Original settings will stay in use.") : deckText("自动探索已完成，下次沿用已验证的设置。",
                    "Automatic testing is complete. The next run will use verified settings.")
        }
        let when = ask && approved != next ? deckText("等待确认", "Awaiting confirmation") : confirmation == nil ? deckText("下次尝试", "Next test") : deckText("下次复测", "Next retest")
        return "\(when) · \(next.title)"
    }

    /// Deliberately omit game paths, launch arguments, environment values,
    /// identifiers and log excerpts. Include only curated option names.
    func report(ask: Bool, translator: String? = nil) -> String {
        var lines = [deckText("GLaDiOS 自动调优 · 性能记录", "GLaDiOS Auto-tune · Performance History"), "\(headline(for: translator)) · \(goal.title) · \(source.title)",
                     goal.detail, nextStep(ask: ask, translator: translator), deckText("低帧按 1000 / P99 毫秒计算，生成帧单列，长停顿为至少 2 秒的间隔。",
                             "The 1% low is 1,000 divided by P99 frame time in milliseconds. Generated frames are listed separately. Long pauses last at least 2 seconds.")]
        let current = !needsBaseline(for: translator)
        if current && !kept.isEmpty {
            lines.append(deckText("已验证的设置", "Verified Settings") + (enabled ? "" : deckText("（当前未启用）", " (currently off)")))
            lines += kept.map(\.line)
        }
        if current, let baseline { lines += ["", deckText("初始基准", "Initial Baseline")] + baseline.measurements }
        if current, !wins.isEmpty, let reference {
            lines += ["", deckText("当前组合复测", "Current Settings Retest")] + reference.measurements
            if let baseline, let delta = reference.difference(from: baseline) {
                lines.append(deckText("相对初始基准 · ", "Compared with initial baseline · ") + delta)
            }
        }
        if current, let fex, let winner = fex.winner {
            lines += ["", deckText("手选实验", "Manual Test") + (enabled ? "" : deckText("（当前未启用）", " (currently off)")), fex.option.line, winner.rates]
        }
        let dates = DeckDateLabels.interface()
        for event in records.reversed() {
            let time = dates.tune(event.date, seconds: true)
            lines += ["", deckText("\(time) · \(event.api.title) · 目标 \(event.resolution) · \(event.goal.title)",
                    "\(time) · \(event.api.title) · Target \(event.resolution) · \(event.goal.title)"),
                      "\(event.title) · \(event.result.title)", event.displayReason]
            lines += event.lines
            if let base = event.reference { lines.append(deckText("对照 · \(base.rates)", "Baseline · \(base.rates)")) }
            if let delta = event.delta { lines.append(delta) }
            if let sample = event.sample {
                lines += sample.measurements
                if !sample.slices.isEmpty {
                    lines.append(deckText("每 5 秒 FPS · ", "FPS every 5 seconds · ") + sample.slices.map { String(format: "%.1f", $0) }.joined(separator: " / "))
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
