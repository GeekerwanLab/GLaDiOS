// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension DeckTuneSample {
    func difference(from other: Self) -> String? {
        guard exclusion == nil, other.exclusion == nil, source == other.source,
              let low, let before = other.low else { return nil }
        return String(format: "平均 %+.1f%% · 低帧 %+.1f%%",
                      (fps / other.fps - 1) * 100, (low / before - 1) * 100)
    }

    var rates: String {
        guard frames >= 2, seconds > 0 else { return "没有足够的原生帧数据" }
        let tail = low.map { String(format: "%.1f", $0) } ?? "—"
        return String(format: "平均 %.1f FPS", fps) + " · 低帧 \(tail) FPS"
    }

    var measurements: [String] {
        var lines = ["\(source.title) · \(String(format: "%.1f", seconds)) 秒有效画面 · \(frames) 个原生帧间隔",
                     rates + (low01.map { String(format: " · 0.1%% 低帧 %.1f FPS", $0) } ?? "")]
        if frames >= 100 && p99 > 0 {
            lines.append(String(format: "P99 %.1f ms · 最长 %.1f ms", p99, worst))
        }
        lines.append(String(format: "长停顿 %llu 次，共 %.1f 秒 · 生成帧 %llu", stalls, stallSeconds, generated))
        if let gpu { lines.append(String(format: "GPU 忙碌 %.0f%%", gpu)) }
        if let busiestCore { lines.append(String(format: "最忙线程占单核 %.0f%%", busiestCore)) }
        if let peakMB {
            lines.append("进程峰值 \(peakMB) MB" + (limitMB.map { " · 上限约 \($0) MB" } ?? ""))
        }
        lines.append("最高温度等级 · \(heat)" + (lowPower ? " · 曾开启低电量模式" : "") +
                     (cap.map { " · 帧率上限 \($0)" } ?? ""))
        return lines
    }
}

extension DeckTuneEvent {
    /// Manual comparisons can span changed settings and never feed into
    /// automated scoring, ranking or future launches.
    func comparing(to earlier: Self) -> String? {
        guard id != earlier.id, let sample, let prior = earlier.sample else { return nil }
        guard let delta = sample.difference(from: prior) else {
            return "采样方式不同或样本无效，请按相同方式重测。"
        }
        var lines = [delta, String(format: "P99 %+.1f ms · 长停顿 %+.1f 秒",
                                   sample.p99 - prior.p99, sample.stallSeconds - prior.stallSeconds)]
        if let current = sample.peakMB, let previous = prior.peakMB {
            lines.append(String(format: "峰值内存 %+.0f MB", Double(current) - Double(previous)))
        }
        if api != earlier.api || resolution != earlier.resolution || sample.cap != prior.cap ||
            (sample.generated > 0) != (prior.generated > 0) || sample.thermal != prior.thermal {
            lines.append("图形路径、显示设置或温度不同，差异仅供参考。")
        }
        return lines.joined(separator: "\n")
    }

    var summary: String {
        var lines = ["\(title) · \(result.title)"]
        if let sample { lines.append(sample.rates) }
        if let delta { lines.append(delta) }
        lines.append(reason)
        return lines.joined(separator: "\n")
    }
}

extension DeckTuneSearch {
    var headline: String {
        if activeRun != nil { return "等待运行结果" }
        if !enabled { return "仅记录" }
        if let fex { return fex.winner == nil ? "手选 FEX 实验" : "已保留 FEX 设置" }
        if reference == nil { return "等待基准" }
        if hold { return "已暂停探索" }
        if capped { return "接近帧率上限" }
        if next == nil { return "自动探索完成" }
        if confirmation != nil { return "等待复测" }
        return "探索中"
    }

    func nextStep(ask: Bool) -> String {
        if activeRun != nil { return "本次分析完成后再决定下一项。" }
        if !enabled { return "记录帧率与卡顿，暂不加载性能设置。开启后每次启动只试一项。" }
        if let fex { return fex.nextStep }
        if reference == nil {
            return source == .scene ? "进入同一游戏场景，打开游戏菜单，点「开始场景采样」。" : "先按原设置游玩至少 45 秒并正常退出，作为比较基准。"
        }
        if hold { return kept.isEmpty ? "下次使用原配置。" : "仅加载已验证的设置。" }
        if capped { return "已接近帧率上限。请在「显示」中提高上限，或选择「稳帧优先」。" }
        guard let next else {
            return kept.isEmpty ? "自动探索已完成，继续使用原配置。" : "自动探索已完成，下次沿用已验证的设置。"
        }
        let when = ask && approved != next ? "等待确认" : confirmation == nil ? "下次尝试" : "下次复测"
        return "\(when) · \(next.title)"
    }

    /// Deliberately omit game paths, launch arguments, environment values,
    /// identifiers and log excerpts. Include only curated option names.
    func report(ask: Bool) -> String {
        var lines = ["GLaDiOS 自动调优 · 性能记录", "\(headline) · \(goal.title) · \(source.title)",
                     goal.detail, nextStep(ask: ask), "低帧按 1000 / P99 毫秒计算，生成帧单列，长停顿为至少 2 秒的间隔。"]
        if !kept.isEmpty {
            lines.append("已验证的设置" + (enabled ? "" : "（当前未启用）"))
            lines += kept.map(\.line)
        }
        if let baseline { lines += ["", "初始基准"] + baseline.measurements }
        if !wins.isEmpty, let reference {
            lines += ["", "当前组合复测"] + reference.measurements
            if let baseline, let delta = reference.difference(from: baseline) {
                lines.append("相对初始基准 · " + delta)
            }
        }
        if let fex, let winner = fex.winner {
            lines += ["", "手选实验" + (enabled ? "" : "（当前未启用）"), fex.option.line, winner.rates]
        }
        let dates = DeckDateLabels.interface()
        for event in records.reversed() {
            let time = dates.tune(event.date, seconds: true)
            lines += ["", "\(time) · \(event.api.rawValue) · 目标 \(event.resolution) · \(event.goal.title)",
                      "\(event.title) · \(event.result.title)", event.reason]
            lines += event.lines
            if let base = event.reference { lines.append("对照 · \(base.rates)") }
            if let delta = event.delta { lines.append(delta) }
            if let sample = event.sample {
                lines += sample.measurements
                if !sample.slices.isEmpty {
                    lines.append("每 5 秒 FPS · " + sample.slices.map { String(format: "%.1f", $0) }.joined(separator: " / "))
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
