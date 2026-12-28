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
                    Label("上次表现", systemImage: "waveform.path.ecg").font(BCDStyle.label(14))
                    Spacer()
                    Text(sample.source.title + " · " + event.result.title)
                        .font(BCDStyle.label(12)).foregroundStyle(BCDStyle.lavender)
                }
                HStack(spacing: 6) {
                    metric("平均 FPS", sample.frames >= 2 ? sample.fps : nil)
                    metric("1% 低帧", sample.low)
                    metric("P99 毫秒", sample.frames >= 100 ? sample.p99 : nil)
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
                                .accessibilityLabel("第 \(i + 1) 段")
                                .accessibilityValue(String(format: "%.1f FPS", sample.slices[i]))
                        }
                    }
                    .frame(height: 38, alignment: .bottom)
                    Text("每 5 秒平均帧率 · 峰值 \(String(format: "%.1f", peak)) FPS")
                        .font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
                }
                Text("\(event.title) · \(event.api.rawValue) · 目标 \(event.resolution) · \(sample.heat)")
                    .font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
                Text(event.result == .skipped || event.result == .stopped ? event.reason : sample.advice)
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
            row("enable", "自动性能优化", symbol: "speedometer",
                detail: model.details.tuning?.repairFirst == true ? "先处理兼容性问题，性能试验已暂缓。" : state.nextStep(ask: ask),
                toggle: state.enabled) { apply(.toggle) }
            if let event = state.latest {
                DeckTuneCard(event: event)
                if event.sample == nil || ((event.trial != nil || event.fex != nil) && event.result != .skipped) {
                    note(event.sample == nil ? event.title + " · " + event.reason : event.reason)
                }
            }
            if let problem { note(problem, warning: true) }
            if let pending {
                row("cancel", "取消更改", symbol: "xmark") { cancel() }
                row("confirm", confirmationTitle(pending), detail: "清除已验证组合与试验进度，保留历史、手动设置和兼容性修复。") {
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
            note("重启 GLaDiOS 后再测试，每次只增加一项。未达标会撤回，运行异常会暂停。手动设置和兼容性修复优先。")
        }
        .foregroundStyle(BCDStyle.text)
        .onChange(of: state.revision) { _, _ in pending = nil; copied = false }
        .onAppear { focus.setNavigator(prefix, owner: navigator, move: move) }
        .onDisappear { focus.removeNavigator(prefix, owner: navigator) }
    }

    @ViewBuilder private var controls: some View {
        heading("优化目标")
        HStack(spacing: 5) {
            ForEach(DeckTuneGoal.allCases, id: \.self) { goal in
                choice(goal.title, "goal." + goal.rawValue, selected: state.goal == goal) {
                    if state.goal != goal { request(.goal(goal), clears: !state.wins.isEmpty) }
                }
            }
        }
        note(state.goal.detail + " 连续两次达到目标才保留。")
        heading("采样方式")
        HStack(spacing: 5) {
            ForEach(DeckTuneSample.Source.allCases, id: \.self) { source in
                choice(source.title, "source." + source.rawValue, selected: state.source == source) {
                    if state.source != source { request(.source(source), clears: state.reference != nil) }
                }
            }
        }
        note(state.source == .scene
             ? "到达同一场景后，在游戏菜单点「开始场景采样」。倒数 3 秒后记录 45 秒。正常退出游戏后判定。"
             : "至少游玩 45 秒，再正常退出。排除 2 秒以上的停顿。尽量使用相同路线和时长。")
    }

    @ViewBuilder private var experiments: some View {
        heading("试验计划")
        if let base = state.baseline {
            row("base", "初始基准", detail: base.rates, still: true)
        }
        if !state.kept.isEmpty, let reference = state.reference {
            let gain = state.baseline.flatMap { reference.difference(from: $0) }
            let detail = ([reference.rates, gain.map { "相对初始基准\n" + $0 }].compactMap { $0 } +
                          state.kept.map(\.line)).joined(separator: "\n")
            row("kept", copied ? "已复制配置行" : "复制已验证组合", symbol: "doc.on.doc", detail: detail) {
                UIPasteboard.general.string = state.kept.map(\.line).joined(separator: "\n")
                copied = true
            }
            row("undo", "撤回最近保留的一项", detail: state.kept.last?.title) {
                focus.focused = prefix + "hold"
                apply(.undo)
            }
        }
        if state.reference != nil {
            row("hold", "暂停探索", detail: "只使用已验证的设置。关闭自动性能优化会停用全部性能调整。",
                toggle: state.hold) { apply(.hold) }
        }
        if let option = state.next, !state.hold {
            let details = [option.detail, option.line].joined(separator: "\n")
            if ask && state.approved != option {
                row("approve", "确认下次尝试 · " + option.title, symbol: "play.circle", detail: details) {
                    if let next = state.next { apply(.select(next)) }
                }
            } else {
                row("approve", option.title, symbol: "bolt.circle", detail: details, still: true)
            }
            if let trial = state.confirmation {
                note("首次试验 · \(trial.sample.rates)\n复测时请保持相同画质与场景。")
            }
            row("skip", "跳过此项", symbol: "forward.end") {
                apply(.skip)
                if state.next == nil { focus.focused = prefix + "enable" }
            }
        }
        if let profile = state.profile, profile.observedDX12 {
            row("geometry", "允许降低曲面细分", detail: "限 D3D12。允许试验更低的几何细节，默认关闭。",
                toggle: state.allowTessellation) { apply(.geometry) }
        }
        if let profile = state.profile, state.reference != nil {
            let choices = state.trialChoices(fex: fexContext)
            if choices.count > 0 {
                row("options", "选择下次试验", symbol: "slider.horizontal.3", value: "\(choices.count) 项",
                    detail: showOptions ? "收起试验清单" : choices.detail) { showOptions.toggle() }
            } else {
                note("当前没有可选的试验项。")
            }
            if showOptions || choices.count == 0 {
                ForEach(choices.ordinary, id: \.self) { option in
                    row("option." + option.rawValue, option.title, value: state.next == option ? "下一项" : nil,
                        detail: option.detail + "\n" + option.line) {
                        apply(.select(option))
                        showOptions = false
                        focus.focused = "game.panel.row.performance.options"
                    }
                }
                let protected = profile.supported.filter { profile.protected.contains($0) }
                if !protected.isEmpty {
                    note("已由全局、推荐或游戏配置指定，自动跳过\n" + protected.map(\.key).joined(separator: "\n"))
                }
                if !state.tried.isEmpty { note("已处理 · " + state.tried.map(\.title).joined(separator: "、")) }
                if !choices.ordinary.isEmpty {
                    note("选择普通试验后会恢复探索并确认下一次试验。")
                }
                if let context = choices.manual { fexChoices(context) }
            }
            row("restart", "重新建立基准", symbol: "arrow.counterclockwise") { request(.restart, clears: true) }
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
            heading("FEX 实验 · 仅手选")
            note("先用此前配置测一次对照。试用和复测都需单独确认，普通探索会暂停。部分游戏可能变慢。")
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
            note("已跳过启动环境、全局设置、游戏配置、推荐或兼容性修复指定的 FEX 项目。")
        }
    }

    @ViewBuilder private func fexPlan(_ plan: DeckTuneFEX.Experiment) -> some View {
        let available = plan.valid(in: fexContext, search: state)
        heading(plan.option.title + " · 仅此游戏")
        if !available {
            note("当前构建、游戏配置或兼容性状态不支持这项实验。", warning: true)
        } else if !state.enabled {
            note("已停止加载此项。")
        }
        note(plan.option.detail + " 模块开启不代表游戏实际用到了可优化的指令。")
        note("\(state.goal.title) · \(state.source.title) · " + state.goal.detail)
        if !state.kept.isEmpty { note("此前组合 · " + state.kept.map(\.title).joined(separator: "、")) }
        if let baseline = plan.baseline { note("开启前 · " + baseline.rates) }
        if let first = plan.first { note("首测 · " + first.rates) }
        if let winner = plan.winner { note("复测 · " + winner.rates) }
        if available && state.enabled && plan.stage.isTest && !plan.approved {
            row("fex.approve", plan.first == nil ? "确认下次试用" : "确认下次复测",
                symbol: "play.circle", detail: plan.option.line) {
                apply(.approveFEX(plan.descriptor))
                focus.focused = prefix + "enable"
            }
        }
        row("fex.cancel", plan.winner == nil ? "取消 FEX 实验" : "撤回 FEX 调整",
            detail: "保留此前组合和记录。普通探索仍暂停，可手动恢复。") {
            apply(.cancelFEX)
            focus.focused = prefix + "enable"
        }
    }

    @ViewBuilder private var results: some View {
        heading("数据与记录")
        if let last = state.latest?.sample {
            row("measurements", "上次采样详情", detail: last.measurements.joined(separator: "\n"), still: true)
        }
        note("低帧按 1000 ÷ P99 帧时间（毫秒）计算。帧率只统计游戏提交的原生帧，生成帧单独列出。")
        row("history", "性能记录", symbol: "clock.arrow.circlepath", value: "\(state.records.count) 次",
            detail: showHistory ? "收起记录" : "查看最近的试验、对照和判定原因。") { showHistory.toggle() }
        if showHistory {
            if state.records.count > 1, state.latest?.sample != nil {
                note("点选一条历史记录，与最近一次比较。此对照不会改变性能设置或判定。")
            }
            let dates = DeckDateLabels.interface()
            ForEach(state.records.reversed()) { event in
                let date = dates.tune(event.date, seconds: false)
                let lines = [date, event.summary] + event.lines
                let comparison = state.latest?.comparing(to: event)
                let selected = compare == event.id
                row(event.id.uuidString, "\(event.api.rawValue) · \(event.resolution)",
                    value: event.id == state.latest?.id ? "最近一次" : comparison == nil ? nil : selected ? "收起对照" : "对比",
                    detail: lines.joined(separator: "\n"), still: comparison == nil) {
                    compare = compare == event.id ? nil : event.id
                }
                if selected, let comparison {
                    row("compared", "最近一次相对本次", detail: comparison, still: true)
                }
            }
        }
        row("share", "分享性能记录", symbol: "square.and.arrow.up",
            detail: "仅含测量数据、性能设置和判定。无游戏路径、账号或日志。") {
            share(state.report(ask: ask))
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
        case .goal(let value): "改为「\(value.title)」并重测"
        case .source(let value): "改用「\(value.title)」并重测"
        default: "确认并重新测量"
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
            problem = "运行中或记录已变化。请等待分析完成并核对新结果。"
        } catch {
            problem = "无法保存性能设置，请检查存储空间。"
        }
        model.reload()
    }
}
