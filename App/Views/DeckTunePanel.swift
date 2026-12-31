// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

struct DeckTuneCard: View {
    let event: DeckTuneEvent

    private func metric(_ title: String, _ number: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
            Text(number.map { String(format: "%.1f", $0) } ?? "—")
                .font(BCDStyle.label(24).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        if let sample = event.sample {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(deckText("上次表现", "Last Session"), systemImage: "waveform.path.ecg").font(BCDStyle.label(14))
                    Spacer()
                    Text(sample.source.title + " · " + event.result.title)
                        .font(BCDStyle.label(12)).foregroundStyle(BCDStyle.lavender)
                }
                HStack(spacing: 6) {
                    metric(deckText("平均 FPS", "Avg. FPS"), sample.frames >= 2 ? sample.fps : nil)
                    metric(deckText("1% 低帧", "1% Low"), sample.low)
                    metric(deckText("P99 毫秒", "P99 ms"), sample.frames >= 100 ? sample.p99 : nil)
                }
                if let delta = event.delta {
                    Text(delta).font(BCDStyle.label(13).monospacedDigit()).foregroundStyle(BCDStyle.lavender)
                }
                if sample.slices.count > 1, let peak = sample.slices.max(), peak > 0 {
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(sample.slices.indices, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 3)
                                .fill(BCDStyle.lavender.opacity(0.8))
                                .frame(height: max(2, min(38, 38 * sample.slices[i] / peak)))
                                .accessibilityLabel(deckText("第 \(i + 1) 段", "Interval \(i + 1)"))
                                .accessibilityValue(String(format: "%.1f FPS", sample.slices[i]))
                        }
                    }
                    .frame(height: 38, alignment: .bottom)
                    Text(deckText("每 5 秒平均帧率 · 峰值 \(String(format: "%.1f", peak)) FPS",
                            "Average FPS every 5 seconds · Peak \(String(format: "%.1f", peak)) FPS"))
                        .font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
                }
                Text(deckText("\(event.title) · \(event.api.title) · 目标 \(event.resolution) · \(sample.heat)",
                        "\(event.title) · \(event.api.title) · Target \(event.resolution) · \(sample.heat)"))
                    .font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
                Text(event.result == .skipped || event.result == .stopped ? event.displayReason : sample.advice)
                    .font(BCDStyle.body(13)).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(BCDStyle.text)
            .padding(14)
            .background(BCDStyle.surfaceRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(BCDStyle.lavender.opacity(0.22)))
            .accessibilityElement(children: .combine)
            .bcdFocusable("game.panel.row.performance.summary") {}
            .id("game.panel.row.performance.summary")
        }
    }
}

struct DeckTunePanel: View {
    @ObservedObject var model: BCDGamePageModel
    let share: (String) -> Void
    // Controller actions are registered on appearance. Read current state
    // from the model again when A is pressed, including the write revision.
    private var state: DeckTuneSearch { model.details.tuning?.performance ?? DeckTuneSearch() }
    private var translator: String? { model.details.tuning?.performanceTranslator }
    private var needsBaseline: Bool { state.needsBaseline(for: translator) }
    private var ask: Bool { model.details.tuning?.asksPerformance == true }
    private let prefix = "game.panel.row.performance."
    @State private var navigator = UUID()
    @State private var returnFocus: String?
    @State private var showOptions = false
    @State private var showHistory = false
    @State private var compare: UUID?
    @State private var problem: String?
    @State private var pending: DeckTuneSearch.Action?
    @State private var copied = false
    @EnvironmentObject private var focus: BCDFocus

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("enable", deckText("自动性能优化", "Automatic Performance Tuning"), symbol: "speedometer",
                detail: model.details.tuning?.repairFirst == true ? deckText("先处理兼容性问题，性能试验已暂缓。", "Tests are paused while GLaDiOS resolves compatibility issues.") : state.nextStep(ask: ask, translator: translator),
                toggle: state.enabled) { apply(.toggle) }
            if let event = state.latest {
                DeckTuneCard(event: event)
                // Keep the previous result in history without inviting a test
                // that cannot be approved for the newly installed translator.
                if !needsBaseline, event.sample == nil || ((event.trial != nil || event.fex != nil) && event.result != .skipped) {
                    note(event.sample == nil ? event.title + " · " + event.displayReason : event.displayReason)
                }
            }
            if let problem { note(problem, warning: true) }
            if let pending {
                row("cancel", deckText("取消更改", "Cancel Changes"), symbol: "xmark") { cancel() }
                row("confirm", confirmationTitle(pending), detail: deckText("清除已验证组合与试验进度，保留历史、手动设置和兼容性修复。",
                        "Clear verified settings and test progress. Keep history, manual settings and compatibility fixes.")) {
                    cancel()
                    apply(pending)
                }
            }
            if let plan = state.fex {
                fexPlan(plan)
            } else {
                controls
                if state.enabled && state.reference != nil { experiments }
            }
            if !state.records.isEmpty { results }
            note(deckText("重启 GLaDiOS 后再测试，每次只增加一项。未达标会撤回，运行异常会暂停。手动设置和兼容性修复优先。",
                    "Restart GLaDiOS to test one change at a time. Changes that miss the target are reverted. Problems pause testing. Manual settings and compatibility fixes take priority."))
        }
        .foregroundStyle(BCDStyle.text)
        .onChange(of: state.revision) { _, _ in pending = nil; copied = false }
        .onAppear { focus.setNavigator(prefix, owner: navigator, move: move) }
        .onDisappear { focus.removeNavigator(prefix, owner: navigator) }
    }

    @ViewBuilder private var controls: some View {
        heading(deckText("优化目标", "Performance Goal"))
        HStack(spacing: 5) {
            ForEach(DeckTuneGoal.allCases, id: \.self) { goal in
                choice(goal.title, "goal." + goal.rawValue, selected: state.goal == goal) {
                    if state.goal != goal { request(.goal(goal), clears: !state.wins.isEmpty) }
                }
            }
        }
        note(state.goal.detail + deckText(" 连续两次达到目标才保留。", " A change must meet the goal twice in a row to be kept."))
        heading(deckText("采样方式", "Sampling Method"))
        HStack(spacing: 5) {
            ForEach(DeckTuneSample.Source.allCases, id: \.self) { source in
                choice(source.title, "source." + source.rawValue, selected: state.source == source) {
                    if state.source != source { request(.source(source), clears: state.reference != nil) }
                }
            }
        }
        note(state.source == .scene
             ? deckText("到达同一场景后，在游戏菜单点「开始场景采样」。倒数 3 秒后记录 45 秒。正常退出游戏后判定。",
                     "Reach the same scene and choose Start Scene Sample in the game menu. Recording begins after 3 seconds and lasts 45 seconds. Exit normally for results.")
             : deckText("至少游玩 45 秒，再正常退出。排除 2 秒以上的停顿。尽量使用相同路线和时长。",
                     "Play for at least 45 seconds, then exit normally. Pauses of 2 seconds or more are excluded. Use a similar route and duration each time."))
    }

    @ViewBuilder private var experiments: some View {
        heading(deckText("试验计划", "Test Plan"))
        if !needsBaseline, let base = state.baseline {
            row("base", deckText("初始基准", "Initial Baseline"), detail: base.rates, still: true)
        }
        if !needsBaseline, !state.kept.isEmpty, let reference = state.reference {
            let gain = state.baseline.flatMap { reference.difference(from: $0) }
            let detail = ([reference.rates, gain.map { deckText("相对初始基准\n", "Compared with the initial baseline\n") + $0 }].compactMap { $0 } +
                          state.kept.map(\.line)).joined(separator: "\n")
            row("kept", copied ? deckText("已复制配置行", "Settings Copied") : deckText("复制已验证组合", "Copy Verified Settings"), symbol: "doc.on.doc", detail: detail) {
                UIPasteboard.general.string = state.kept.map(\.line).joined(separator: "\n")
                copied = true
            }
            row("undo", deckText("撤回最近保留的一项", "Undo Last Accepted Change"), detail: state.kept.last?.title) {
                focus.focused = prefix + "hold"
                apply(.undo)
            }
        }
        if state.reference != nil {
            row("hold", deckText("暂停探索", "Pause Testing"), detail: deckText("只使用已验证的设置。关闭自动性能优化会停用全部性能调整。",
                    "Use only verified settings. Turning off automatic performance tuning disables all performance changes."),
                toggle: state.hold) { apply(.hold) }
        }
        if !needsBaseline, let option = state.next, !state.hold {
            let details = [option.detail, option.line].joined(separator: "\n")
            if ask && state.approved != option {
                row("approve", deckText("确认下次尝试 · ", "Confirm Next Test · ") + option.title, symbol: "play.circle", detail: details) {
                    if let next = state.next { apply(.select(next)) }
                }
            } else {
                row("approve", option.title, symbol: "bolt.circle", detail: details, still: true)
            }
            if let trial = state.confirmation {
                note(deckText("首次试验 · \(trial.sample.rates)\n复测时请保持相同画质与场景。",
                        "First run · \(trial.sample.rates)\nKeep the same scene and graphics settings for the retest."))
            }
            row("skip", deckText("跳过此项", "Skip This Change"), symbol: "forward.end") {
                apply(.skip)
                if state.next == nil { focus.focused = prefix + "enable" }
            }
        }
        if let profile = state.profile, profile.observedDX12 {
            row("geometry", deckText("允许降低曲面细分", "Allow Lower Tessellation"), detail: deckText("限 D3D12。允许试验更低的几何细节，默认关闭。",
                    "D3D12 only. Allow tests with less geometric detail. Off by default."),
                toggle: state.allowTessellation) { apply(.geometry) }
        }
        if !needsBaseline, let profile = state.profile, state.reference != nil {
            let choices = state.trialChoices(for: translator, fex: fexContext)
            if choices.count > 0 {
                row("options", deckText("选择下次试验", "Choose Next Test"), symbol: "slider.horizontal.3", value: deckText("\(choices.count) 项", "Options: \(choices.count)"),
                    detail: showOptions ? deckText("收起试验清单", "Hide Tests") : choices.detail) { showOptions.toggle() }
            } else {
                note(deckText("当前没有可选的试验项。", "No tests available right now."))
            }
            if showOptions || choices.count == 0 {
                ForEach(choices.ordinary, id: \.self) { option in
                    row("option." + option.rawValue, option.title, value: state.next == option ? deckText("下一项", "Next") : nil,
                        detail: option.detail + "\n" + option.line) {
                        apply(.select(option))
                        showOptions = false
                        focus.focused = "game.panel.row.performance.options"
                    }
                }
                let protected = profile.supported.filter { profile.protected.contains($0) }
                if !protected.isEmpty {
                    note(deckText("已由全局、推荐或游戏配置指定，自动跳过\n",
                            "Skipped because global, recommended or game settings already specify these values\n") + protected.map(\.key).joined(separator: "\n"))
                }
                if !state.tried.isEmpty { note(deckText("已处理 · ", "Completed · ") + state.tried.map(\.title).joined(separator: deckText("、", ", "))) }
                if !choices.ordinary.isEmpty {
                    note(deckText("选择普通试验后会恢复探索并确认下一次试验。",
                            "Choosing a standard test resumes tuning and confirms the next test."))
                }
                if let context = choices.manual { fexChoices(context) }
            }
        }
        if state.reference != nil {
            row("restart", deckText("重新建立基准", "Measure a New Baseline"), symbol: "arrow.counterclockwise") { request(.restart, clears: true) }
        }
    }

    private var fexContext: DeckTuneFEX.Context? {
        #if IDECK_PREVIEW
        return DeckTunePreview.fexContext
        #else
        guard let game = model.game, let backend = model.backend as? BCDGamePageLive,
              let entry = backend.entry(for: game) else { return nil }
        return DeckTuneLive.fexChoices(entry)
        #endif
    }

    @ViewBuilder private func fexChoices(_ context: DeckTuneFEX.Context) -> some View {
        if !context.available.isEmpty {
            heading(deckText("FEX 实验 · 仅手选", "FEX Tests · Manual Only"))
            note(deckText("先用此前配置测一次对照。试用和复测都需单独确认，普通探索会暂停。部分游戏可能变慢。",
                    "Measure the previous settings first. Confirm the test and retest separately. Automatic testing pauses. Some games may run slower."))
            ForEach(context.available, id: \.self) { option in
                row("fex." + option.rawValue, option.title, symbol: "cpu",
                    detail: option.detail + "\n" + option.line) {
                    apply(.startFEX(option, context))
                    showOptions = false
                    focus.focused = prefix + "enable"
                }
            }
        }
        if context.available.count != DeckTuneFEX.allCases.filter({ $0.supports(context.bits) }).count {
            note(deckText("已跳过启动环境、全局设置、游戏配置、推荐或兼容性修复指定的 FEX 项目。",
                    "Settings specified by the launch environment, global settings, game settings, recommendations or compatibility fixes were skipped."))
        }
    }

    @ViewBuilder private func fexPlan(_ plan: DeckTuneFEX.Experiment) -> some View {
        let available = !needsBaseline && plan.valid(in: fexContext, search: state)
        heading(plan.option.title + deckText(" · 仅此游戏", " · This game only"))
        if !available {
            note(deckText("当前构建、游戏配置或兼容性状态不支持这项实验。",
                    "This build, game configuration or compatibility state doesn’t support this test."), warning: true)
        } else if !state.enabled {
            note(deckText("已停止加载此项。", "This setting is no longer applied."))
        }
        note(plan.option.detail + deckText(" 模块开启不代表游戏实际用到了可优化的指令。",
                " Turning on a module doesn’t mean the game uses the instructions it optimizes."))
        note("\(state.goal.title) · \(state.source.title) · " + state.goal.detail)
        if !state.kept.isEmpty { note(deckText("此前组合 · ", "Previous settings · ") + state.kept.map(\.title).joined(separator: deckText("、", ", "))) }
        if let baseline = plan.baseline { note(deckText("开启前 · ", "Before · ") + baseline.rates) }
        if let first = plan.first { note(deckText("首测 · ", "First test · ") + first.rates) }
        if let winner = plan.winner { note(deckText("复测 · ", "Retest · ") + winner.rates) }
        if available && state.enabled && plan.stage.isTest && !plan.approved {
            row("fex.approve", plan.first == nil ? deckText("确认下次试用", "Confirm Next Test") : deckText("确认下次复测", "Confirm Retest"),
                symbol: "play.circle", detail: plan.option.line) {
                apply(.approveFEX(plan.descriptor))
                focus.focused = prefix + "enable"
            }
        }
        row("fex.cancel", plan.winner == nil ? deckText("取消 FEX 实验", "Cancel FEX Test") : deckText("撤回 FEX 调整", "Undo FEX Change"),
            detail: deckText("保留此前组合和记录。普通探索仍暂停，可手动恢复。",
                    "Keep earlier settings and results. Automatic testing stays paused until you resume it.")) {
            apply(.cancelFEX)
            focus.focused = prefix + "enable"
        }
    }

    @ViewBuilder private var results: some View {
        heading(deckText("数据与记录", "Data & History"))
        if let last = state.latest?.sample {
            row("measurements", deckText("上次采样详情", "Last Sample"), detail: last.measurements.joined(separator: "\n"), still: true)
        }
        note(deckText("低帧按 1000 ÷ P99 帧时间（毫秒）计算。帧率只统计游戏提交的原生帧，生成帧单独列出。",
                "The 1% low is 1,000 divided by the P99 frame time in milliseconds. FPS counts only native frames submitted by the game. Generated frames are listed separately."))
        row("history", deckText("性能记录", "Performance History"), symbol: "clock.arrow.circlepath", value: deckText("\(state.records.count) 次", "Runs: \(state.records.count)"),
            detail: showHistory ? deckText("收起记录", "Hide History") : deckText("查看最近的试验、对照和判定原因。", "Review recent tests, baselines and reasons for each result.")) { showHistory.toggle() }
        if showHistory {
            if state.records.count > 1, state.latest?.sample != nil {
                note(deckText("点选一条历史记录，与最近一次比较。此对照不会改变性能设置或判定。",
                        "Choose an earlier run to compare it with the latest. This won’t affect settings or test results."))
            }
            let dates = DeckDateLabels.interface()
            ForEach(state.records.reversed()) { event in
                let date = dates.tune(event.date, seconds: false)
                let lines = [date, event.summary] + event.lines
                let comparison = state.latest?.comparing(to: event)
                let selected = compare == event.id
                row(event.id.uuidString, "\(event.api.title) · \(event.resolution)",
                    value: event.id == state.latest?.id ? deckText("最近一次", "Latest") : comparison == nil ? nil : selected ? deckText("收起对照", "Hide Comparison") : deckText("对比", "Compare"),
                    detail: lines.joined(separator: "\n"), still: comparison == nil) {
                    compare = compare == event.id ? nil : event.id
                }
                if selected, let comparison {
                    row("compared", deckText("最近一次相对本次", "Latest vs. This Run"), detail: comparison, still: true)
                }
            }
        }
        row("share", deckText("分享性能记录", "Share Performance History"), symbol: "square.and.arrow.up",
            detail: deckText("仅含测量数据、性能设置和判定。无游戏路径、账号或日志。",
                    "Includes measurements, performance settings and results only. Game paths, accounts and logs are excluded.")) {
            share(state.report(ask: ask, translator: translator))
        }
    }

    private func row(_ id: String, _ title: String, symbol: String? = nil, value: String? = nil,
                     detail: String? = nil, toggle: Bool? = nil, still: Bool = false,
                     run: @escaping () -> Void = {}) -> some View {
        BCDGameRowView(row: BCDGameRow(id: "performance." + id, title: title, symbol: symbol,
                                      value: value, detail: detail, toggle: toggle, still: still, run: run))
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(BCDStyle.label(14)).padding(.top, 6).padding(.leading, 4).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, warning: Bool = false) -> some View {
        Text(text).font(BCDStyle.body(13)).foregroundStyle(warning ? BCDStyle.amber : BCDStyle.textSoft)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }

    private func choice(_ title: String, _ suffix: String, selected: Bool,
                        action: @escaping () -> Void) -> some View {
        let id = "game.panel.row.performance." + suffix
        return Button(action: action) {
            Text(title).font(BCDStyle.label(14)).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? BCDStyle.lavender : BCDStyle.textSoft)
                .background(selected ? BCDStyle.lavender.opacity(0.16) : BCDStyle.surface,
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? BCDStyle.lavender : .clear))
        }
        .buttonStyle(.plain)
        .bcdFocusable(id, cornerRadius: 12, action: action)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
        .id(id)
    }

    private func confirmationTitle(_ action: DeckTuneSearch.Action) -> String {
        switch action {
        case .goal(let value): deckText("改为「\(value.title)」并重测", "Switch to “\(value.title)” and Retest")
        case .source(let value): deckText("改用「\(value.title)」并重测", "Use “\(value.title)” and Retest")
        default: deckText("确认并重新测量", "Confirm and Remeasure")
        }
    }

    private func request(_ action: DeckTuneSearch.Action, clears: Bool) {
        guard clears else { apply(action); return }
        returnFocus = focus.focused
        pending = action
        focus.focused = prefix + "cancel"
    }

    private func cancel() {
        pending = nil
        focus.focused = returnFocus == prefix + "restart" ? prefix + "enable" : returnFocus
    }

    // Geometry alone skips the two-button source row when it sits between
    // the three goals and the full-width baseline. Traverse visible rows.
    private func move(_ direction: BCDMove) -> Bool {
        guard let id = focus.focused else { return false }
        var rows: [[String]] = []
        for key in focus.visibleControls(prefix) {
            if let last = rows.last?.last, let a = focus.frame(of: last), let b = focus.frame(of: key),
               abs(a.midY - b.midY) < 12 {
                rows[rows.count - 1].append(key)
            } else { rows.append([key]) }
        }
        guard let y = rows.firstIndex(where: { $0.contains(id) }), let x = rows[y].firstIndex(of: id) else { return false }
        switch direction {
        case .up, .down:
            let i = y + (direction == .up ? -1 : 1)
            guard rows.indices.contains(i) else { return false }
            let selected = [prefix + "goal." + state.goal.rawValue, prefix + "source." + state.source.rawValue]
            focus.focused = rows[i].first { selected.contains($0) } ?? rows[i].first
        case .left, .right:
            let i = x + (direction == .left ? -1 : 1)
            if rows[y].indices.contains(i) { focus.focused = rows[y][i] }
        }
        return true
    }

    private func apply(_ action: DeckTuneSearch.Action) {
        problem = nil
        pending = nil
        do {
            #if IDECK_PREVIEW
            try DeckTunePreview.change(action)
            #else
            guard let game = model.game, let backend = model.backend as? BCDGamePageLive,
                  let entry = backend.entry(for: game), DeckTuneLive.eligible(entry),
                  AutoTune.enabled, AutoTune.isOn(entry.windowsPath),
                  !AutoTune.analysisPending(entry.windowsPath), LibraryModel.shared.current == nil,
                  let file = DeckTuneLive.store(entry.windowsPath) else { throw DeckTuneStore.Failure.changed }
            _ = try file.change(action, expecting: state.revision)
            #endif
        } catch DeckTuneStore.Failure.changed {
            problem = deckText("运行中或记录已变化。请等待分析完成并核对新结果。",
                    "A game is running or the record has changed. Wait for analysis to finish and review the latest results.")
        } catch {
            problem = deckText("无法保存性能设置，请检查存储空间。", "Couldn’t save performance settings. Check free space.")
        }
        model.reload()
    }
}
