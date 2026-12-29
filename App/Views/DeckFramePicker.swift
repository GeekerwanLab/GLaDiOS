// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension DeckFrameMode {
    var label: String {
        switch self {
        case .off: deckText("关闭", "Off")
        case .metal: "MetalFX 2×"
        case .video2: deckText("系统视频插帧 2×", "System Video Interpolation 2×")
        case .video4: deckText("系统视频插帧 4×", "System Video Interpolation 4×")
        case .lossless2: "Lossless Scaling 2×"
        case .lossless3: "Lossless Scaling 3×"
        case .lossless4: "Lossless Scaling 4×"
        }
    }
}

/// Shared presentation for launch settings, the live HUD menu and the offline preview.
struct DeckFramePicker {
    let metal: Bool
    let video: Bool
    var lossless = true

    func setting(_ choice: DeckFrameMode, inherited: DeckFrameMode = .off) -> BCDGameSetting {
        let modes = DeckFrameMode.choices(metal: metal, video: video, lossless: true, current: choice)
        let list = modes.map { mode -> BCDGameChoice in
            var title = mode.label
            var group = deckText("常用", "Common")
            if mode == .metal { title += metal ? deckText(" · 推荐", " · Recommended") : deckText(" · 当前不可用", " · Unavailable") }
            if mode.videoFrames != nil { group = deckText("系统视频插帧 · 实验性", "System Video Interpolation · Experimental") }
            if mode.losslessFrames != nil { group = deckText("Lossless Scaling · 需单独购买", "Lossless Scaling · Separate Purchase") }
            return BCDGameChoice(value: mode.rawValue, label: title, group: group)
        }
        var hint = metal ? deckText("建议原始帧率稳定在 40 FPS 以上时先试 MetalFX 2×。", "If the original frame rate stays above 40 FPS, try MetalFX 2× first.") :
            deckText("当前设备或图形路径不支持 MetalFX 帧生成。", "This device or graphics path doesn’t support MetalFX frame generation.")
        hint += deckText("插帧会增加延迟，快速移动时可能出现重影。", " Frame generation adds latency and may cause ghosting during fast motion.")
        if video { hint += deckText("系统视频插帧会同时开启实时超分与帧生成。", " System video interpolation also enables live upscaling and frame generation.") }
        hint += deckText("请先在「设置 › 推荐 › 图形与显示 › Lossless Scaling 插帧」中完成配置。", " Set up Lossless Scaling in Settings › Graphics & Display › Lossless Scaling first.")
        let available = modes.contains(inherited) && (inherited != .metal || metal)
        return BCDGameSetting(id: "framegen", title: deckText("帧生成", "Frame Generation"), kind: .choice(list),
                              value: choice.rawValue, defaultValue: available ? inherited.rawValue : "", note: hint)
    }

    func section(saved: DeckFrameMode, running: DeckFrameMode, session: DeckFrameMode.Session,
                 controls: [BCDMenuRow] = []) -> BCDMenuSection? {
        let modes = DeckFrameMode.choices(metal: metal, video: video, lossless: lossless, current: saved)
        guard modes.count > 1 || !controls.isEmpty else { return nil }
        let buttons = modes.map { mode -> BCDChoice in
            let label = mode.label.replacingOccurrences(of: "Lossless Scaling ", with: "LS ")
                .replacingOccurrences(of: deckText("系统视频插帧 ", "System Video Interpolation "), with: deckText("视频插帧 ", "Video Interpolation "))
            return BCDChoice(id: mode.rawValue, title: label)
        }
        var notes: [String] = []
        if metal { notes.append(deckText("推荐先试 MetalFX 2×。", "Try MetalFX 2× first.")) }
        if lossless || saved.losslessFrames != nil { notes.append(deckText("LS 指 Lossless Scaling。", "LS stands for Lossless Scaling.")) }
        if session == .locked { notes.append(deckText("重启游戏后生效。", "Restart the game to apply changes.")) }
        else { notes.append(deckText("更换插帧技术需重启游戏。", "Restart the game to change interpolation methods.")) }
        var rows = [BCDMenuRow(id: "mm.frames", title: deckText("帧生成", "Frame Generation"), detail: notes.joined(separator: DeckLanguage.isChinese ? "" : " "),
                               kind: .choice(buttons, selected: saved.rawValue))]
        if saved.losslessFrames != nil && !lossless {
            rows.append(BCDMenuRow(id: "mm.frames.setup", title: deckText("请先在「设置 › 推荐 › 图形与显示 › Lossless Scaling 插帧」中完成配置。", "Set up Lossless Scaling in Settings › Graphics & Display › Lossless Scaling first."),
                                   kind: .note(.warm)))
        } else if saved == .metal && !metal {
            rows.append(BCDMenuRow(id: "mm.frames.unavailable", title: deckText("当前设备或图形路径不支持 MetalFX 帧生成。", "This device or graphics path doesn’t support MetalFX frame generation."),
                                   kind: .note(.warm)))
        } else if saved != running {
            let next = saved == .off ? deckText("下次启动时关闭", "Off next launch") : deckText("下次启动使用 ", "Next launch · ") + saved.label
            let text = session.accepts(saved) ? deckText("尚未切换到所选方案", "The selected method isn’t active yet") : next
            let now = running == .off ? deckText("本次未插帧", "Off this session") : deckText("本次使用 ", "This session · ") + running.label
            rows.append(BCDMenuRow(id: "mm.frames.pending", title: now + deckText("，", ", ") + text + deckText("。", ". "),
                                   symbol: "arrow.clockwise.circle", kind: .note(.warm)))
        }
        rows.append(contentsOf: controls)
        return BCDMenuSection(id: "mm.frames", rows: rows)
    }
}
