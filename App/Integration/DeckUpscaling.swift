// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// One set of game settings for Recommended, Display, search and the offline preview.
/// Opening a page must never rewrite the user's scale or pin an automatic preset.
enum DeckUpscaling {
    typealias FX = BCDLocalFX
    static let spatial = BCDUpscale.key
    static var stagedTitle: String { deckText("MetalFX 分级超分", "Two-Stage MetalFX Upscaling") }
    static var fit: String { deckText("适配屏幕", "Fit to Screen") }
    private static var off: String { deckText("关闭", "Off") }

    static func shortcut(in display: BCDGameSettingGroup) -> BCDGameSetting? {
        // A single spatial choice or native Mac switch needs no extra page.
        display.settings.first {
            [DeckGameSubmenu.upscaling.id, spatial, FX.key, "deckMacSpatial"].contains($0.id)
        }
    }

    static func summary(_ items: [BCDGameSetting]) -> String {
        if items.contains(where: { $0.id == "bcd-fx-error" }) {
            return deckText("请检查设置", "Check Settings")
        }
        if let mode = items.first(where: { $0.id == FX.key }), !mode.value.isEmpty {
            let preset = DeckFXDraft([FX.key: mode.value]).friendly
            if mode.value == "temporal" { return preset }
            return deckText("分级 · \(preset)", "Two-Stage · \(preset)")
        }
        guard let single = items.first(where: { $0.id == spatial }) else { return off }
        let label = selected(single)
        if single.value == "1" || single.value == "off" { return off }
        if single.value.isEmpty && !single.choices.contains(where: { $0.value == "1" }) { return label }
        return deckText("纯空域 · \(label)", "Spatial · \(label)")
    }

    private static func selected(_ setting: BCDGameSetting) -> String {
        setting.choices.first { $0.value == setting.value }?.label ?? setting.value
    }

    /// Compare methods in the overview. Explain the values in each picker.
    static func choiceNote(_ setting: BCDGameSetting) -> String? {
        switch setting.id {
        case FX.key:
            return deckText("可以从「均衡」开始。档位后的数字是预计渲染分辨率。想提高帧率可选「性能」，想保留更多细节可选「画质」。「仅时域」跳过最后的空域放大。重启游戏后，按提示在游戏内开启时域超分。",
                            "Start with Balanced. The numbers show the estimated render resolution. Try Performance for a higher frame rate or Quality for more detail. Temporal Only skips spatial enlargement. Restart the game and enable the suggested temporal upscaler in the game.")
        case spatial:
            return deckText("先调低游戏分辨率，再试「适配屏幕」。MetalFX 会按屏幕大小自动放大，最多 2 倍。画面已接近屏幕大小时不会放大。也可选固定倍率，菜单和字幕会一起放大。",
                            "Lower the game resolution and try Fit to Screen. MetalFX scales up to 2× and skips scaling if the image is already close to screen size. You can also choose a fixed scale. Menus and subtitles scale with the image.")
        default: return setting.note
        }
    }

    static func describe(_ row: inout BCDGameRow, setting: BCDGameSetting) {
        if [FX.source, FX.key].contains(setting.id), !setting.choices.contains(where: { $0.value == setting.value }) {
            row.value = setting.id == FX.source && setting.value == "xess"
                ? deckText("XeSS（不可用）", "XeSS (Unavailable)")
                : deckText("请重新选择", "Choose Again")
            return
        }
        guard setting.id == spatial || setting.id == FX.key else { return }
        row.value = selected(setting)
        guard setting.id == spatial, setting.locked != nil else { return }
        // A saved spatial factor isn't an error or a second active scaler.
        // Render the explanation at full contrast, with no actionable chevron.
        row.still = true
        row.chevron = false
        row.changed = false
        row.tone = .normal
        row.value = nil
    }

    static func install(_ stages: [BCDGameSetting], in settings: inout [BCDGameSetting], inherited: String?) {
        guard let index = settings.firstIndex(where: { $0.id == spatial }) else {
            settings += stages
            return
        }
        var single = settings[index]
        single.title = deckText("纯空域超分", "Spatial Upscaling Only")
        single.note = deckText("适用于 DX11 和 DX12 游戏，无需游戏支持时域超分。MetalFX 直接放大当前帧，包括菜单和字幕。可先调低游戏分辨率，再选「适配屏幕」。",
                               "Works in DX11 and DX12 games even without temporal upscaling. MetalFX enlarges each frame, including menus and subtitles. Try lowering the game resolution and selecting Fit to Screen.")
        let value = inherited?.trimmingCharacters(in: .whitespacesAndNewlines)
        let global = value == BCDUpscale.fit ? fit : BCDUpscale.factor(value).map { String(format: "%g×", $0) }
        single.kind = .choice(spatialChoices(single.choices, global: global))
        if stages.contains(where: { $0.id == FX.key && !$0.value.isEmpty }) {
            let saved = selected(single)
            if single.value == "1" || single.value == "off" || (single.value.isEmpty && global == nil) {
                single.locked = deckText("直接放大当前帧，包括菜单和字幕。先关闭上方的分级超分，就能在这里选择倍率。",
                                         "Enlarges each frame, including menus and subtitles. To use it alone, turn off two-stage upscaling above and choose a scale here.")
            } else if stages.contains(where: { $0.id == "bcd-fx-error" }) {
                single.locked = deckText("已保留「\(saved)」。关闭上方的分级超分后，可在这里调整倍率。",
                                         "Your saved setting is \(saved). Turn off two-stage upscaling above to adjust the scale here.")
            } else {
                single.locked = deckText("已暂停「\(saved)」。关闭上方的分级超分后会自动恢复。菜单和字幕也会随画面一起放大。",
                                         "The saved setting \(saved) is paused. Turn off two-stage upscaling above to restore it. Menus and subtitles scale with the image.")
            }
        }
        settings[index] = single
        settings.insert(contentsOf: stages, at: index)
        if settings[index].id == FX.key {
            settings[index].heading = deckText("两种方式不会叠加", "One method at a time")
        }
    }

    /// The empty profile line inherits the global value. An explicit 1×
    /// overrides an active global scale without changing it for other games.
    private static func spatialChoices(_ original: [BCDGameChoice], global: String?) -> [BCDGameChoice] {
        var choices = original
        // The live profile reader appends a stored override as a custom
        // choice. Keep Off beside Global both before and after a reload.
        if let index = choices.firstIndex(where: { $0.value == "1" || $0.value == "off" }) {
            let existing = choices.remove(at: index)
            choices.insert(existing, at: min(1, choices.endIndex))
        } else if global != nil {
            choices.insert(BCDGameChoice(value: "1", label: off), at: min(1, choices.endIndex))
        }
        for i in choices.indices {
            switch choices[i].value {
            case "":
                if let global {
                    choices[i].label = deckText("跟随全局（\(global)）", "Global (\(global))")
                } else if choices.contains(where: { $0.value == "1" || $0.value == "off" }) {
                    choices[i].label = deckText("跟随全局（关闭）", "Global (Off)")
                } else {
                    choices[i].label = off
                }
            case "1", "off": choices[i].label = off
            case BCDUpscale.fit: choices[i].label = fit
            default: break // Keep custom factors and future engine choices.
            }
        }
        return choices
    }
}

extension DeckUpscaling {
    /// A stored input can become unavailable after changing the launch option.
    /// Keep it editable and never offer in-game instructions for an invalid path.
    static func inputIssue(_ draft: DeckFXDraft, canXeSS: Bool) -> String? {
        guard draft.enabled else { return nil }
        if draft.xess && !canXeSS {
            return deckText("当前启动方式不支持 XeSS。请以 64 位 DX12 模式启动游戏，或改选其他时域输入。",
                            "XeSS is unavailable with these launch settings. Run the 64-bit DX12 version or choose another temporal input.")
        }
        if !draft.bridged && (draft.automatic || draft.source != "native") {
            return deckText("无法识别已保存的时域输入。请重新选择时域输入或关闭分级超分。",
                            "The saved temporal input is unknown. Choose another input or turn off two-stage upscaling.")
        }
        return nil
    }

    /// The live adapter supplies detection, capabilities and receipts. Keep
    /// planning here identical to the launch path, including Temporal Only.
    static func stages(_ values: [String: String], component: DeckAutomaticFX.Component?,
                       resolution: String, screen: FX.Size, canXeSS: @autoclosure () -> Bool,
                       capability: (temporal: Bool, spatial: Bool), wukong: Bool) -> [BCDGameSetting] {
        let draft = DeckFXDraft(values)
        var choices = [BCDGameChoice(value: "", label: off)]
        if let component {
            let label: String
            if component.dual {
                label = deckText("自动 · DLSS 优先，XeSS 备用", "Automatic · DLSS First, XeSS Fallback")
            } else if component == .standby {
                label = deckText("自动 · XeSS 待命", "Automatic · XeSS Ready")
            } else {
                let input = component.source == "xess" ? "XeSS" : "DLSS"
                label = deckText("自动 · \(input) → MetalFX", "Automatic · \(input) → MetalFX")
            }
            choices.append(BCDGameChoice(value: "auto", label: label))
        }
        for (id, name, _, _) in FX.presets {
            var label = name
            if case .success(let plan?) = FX.plan([FX.key: id], resolution: resolution, screen: screen) {
                label += " · \(plan.render)"
            }
            choices.append(BCDGameChoice(value: id, label: label))
        }
        choices.append(BCDGameChoice(value: "custom", label: deckText("自定义", "Custom")))
        let note = deckText("适合支持 DLSS、XeSS 或其他时域超分的 64 位 DX12 游戏。先用多帧重建细节，再按需放大。选好档位后重启游戏，按提示在游戏内开启对应选项。",
                            "For 64-bit DX12 games with DLSS, XeSS or another temporal upscaler. Rebuilds detail from multiple frames, then scales up as needed. Pick a preset, restart the game and enable the suggested option in the game.")
        var rows = [BCDGameSetting(id: FX.key, title: stagedTitle, kind: .choice(choices), value: draft.mode, note: note)]
        guard draft.enabled else { return rows }
        let allowsXeSS = (!draft.automatic || draft.xess) && canXeSS()
        if !draft.automatic { rows.append(source(draft, canXeSS: allowsXeSS)) }
        if draft.custom { rows += scales(draft) }
        if let issue = inputIssue(draft, canXeSS: allowsXeSS) {
            rows.append(error(issue))
            return rows
        }

        switch FX.plan(values, resolution: resolution, screen: screen) {
        case .success(let plan?):
            guard (capability.temporal || !draft.bridged) && (capability.spatial || plan.middle == plan.output) else {
                let reason = draft.bridged && !capability.temporal
                    ? deckText("此设备不支持 MetalFX 时域重建。请选择「游戏自带时域超分」或关闭分级超分。",
                               "This device lacks MetalFX temporal upscaling. Choose In-Game Temporal Upscaling or turn off two-stage upscaling.")
                    : deckText("此设备不支持空域放大。请选择「仅时域」或把空域倍率设为 1。",
                               "This device lacks spatial upscaling. Choose Temporal Only or set the spatial scale to 1.")
                rows.append(error(reason))
                return rows
            }
            var guide = plan.gameNote(path: draft.source, wukong: wukong)
            if draft.automatic && component == .standby {
                guide = deckText("尚未检测到超分组件。若游戏提供 XeSS，请开启 XeSS 并关闭游戏内的帧生成。否则可关闭分级超分，改用纯空域超分。",
                                 "No upscaler detected yet. If the game offers XeSS, enable it and turn off in-game frame generation. Otherwise turn off two-stage upscaling and try spatial upscaling alone.")
            } else if draft.automatic {
                if component?.dual == true {
                    guide = deckText("在游戏内优先选择 DLSS，若没有则选 XeSS。", "Choose DLSS in the game, or XeSS if DLSS is unavailable.")
                }
                guide += deckText("请关闭游戏内的帧生成。", " Turn off the game’s own frame generation.")
            }
            rows.append(BCDGameSetting(id: "bcd-fx-game-scale", title: deckText("游戏内建议比例", "Suggested In-Game Scale"),
                                       kind: .info, value: plan.gameScale, note: guide))
            rows.append(BCDGameSetting(id: "bcd-fx-summary", title: deckText("预计输出", "Estimated Output"), kind: .info,
                                       value: plan.labels, note: deckText("从左到右依次为游戏渲染、时域重建和最终输出的分辨率。",
                                                                        "From left to right, the render, temporal and final output resolutions.")))
            rows.append(BCDGameSetting(id: "bcd-fx-factors", title: deckText("两段倍率", "Scale Factors"), kind: .info,
                                       value: plan.factors, note: deckText("空域倍率为 1 时只做时域重建。若菜单或字幕模糊，可调低空域倍率。",
                                                                        "A spatial scale of 1 skips the final enlargement. Reduce it if menus or subtitles look blurry.")))
        case .failure(let issue): rows.append(error(issue.message))
        case .success(nil): break
        }
        return rows
    }

    private static func error(_ reason: String) -> BCDGameSetting {
        BCDGameSetting(id: "bcd-fx-error", title: deckText("分级超分未生效", "Two-Stage Upscaling Inactive"),
                       kind: .info, value: reason)
    }

    private static func source(_ draft: DeckFXDraft, canXeSS: Bool) -> BCDGameSetting {
        var choices = [BCDGameChoice(value: "ngx", label: deckText("DLSS 接口 → MetalFX", "DLSS Interface → MetalFX"))]
        if canXeSS { choices.append(BCDGameChoice(value: "xess", label: deckText("XeSS 接口 → MetalFX", "XeSS Interface → MetalFX"))) }
        choices.append(BCDGameChoice(value: "native", label: deckText("游戏自带时域超分", "In-Game Temporal Upscaling")))
        let note: String
        if draft.xess && !canXeSS {
            note = deckText("可改用 DLSS 接口或游戏自带的时域超分。", "Try the DLSS interface or the game’s own temporal upscaler.")
        } else if !choices.contains(where: { $0.value == draft.source }) {
            note = deckText("请选择当前游戏可用的时域输入。", "Choose a temporal input available in this game.")
        } else if draft.xess {
            note = deckText("在游戏内选择 XeSS 超分，关闭游戏内的帧生成。MetalFX 用游戏提供的颜色、深度和运动矢量重建画面。",
                            "Select XeSS upscaling and disable the game’s own frame generation. MetalFX reconstructs the image using the game’s color, depth and motion vectors.")
        } else if draft.ngx {
            note = deckText("在游戏内选择 DLSS 超分辨率，关闭游戏内的帧生成。MetalFX 需要游戏提供深度和运动矢量。仅本次启动向游戏报告 RTX 4090，显存按实际额度。若没有 DLSS，改选游戏自带时域超分。",
                            "Select DLSS Super Resolution and disable the game’s own frame generation. MetalFX needs depth and motion vectors. For this launch the game sees an RTX 4090 with the actual memory allowance. If DLSS is unavailable, try the game’s temporal upscaler.")
        } else {
            note = deckText("在游戏内开启时域超分并调整渲染比例。游戏负责重建细节，MetalFX 只在需要时放大结果。",
                            "Enable temporal upscaling and adjust the render scale in the game. The game reconstructs detail. MetalFX enlarges the result if needed.")
        }
        return BCDGameSetting(id: FX.source, title: deckText("时域输入", "Temporal Input"), kind: .choice(choices),
                              value: draft.source, defaultValue: "ngx", note: note)
    }

    private static func scales(_ draft: DeckFXDraft) -> [BCDGameSetting] {
        let auto = deckText("自动", "Automatic")
        return [
            BCDGameSetting(id: FX.input, title: deckText("渲染分辨率", "Render Resolution"),
                           kind: .text(prompt: deckText("宽×高", "Width × Height")), value: draft.input,
                           note: deckText("输入偶数宽高，例如 960×626。留空会根据两段倍率计算。",
                                          "Enter even dimensions such as 960×626. Leave blank to calculate from both scale factors."), blank: auto),
            BCDGameSetting(id: FX.temporal, title: deckText("时域倍率", "Temporal Scale"), kind: .text(prompt: "1.00 – 2.00"), value: draft.temporal,
                           note: deckText("第一段。输入 1 到 2 之间的倍率，例如 1.5。留空可由另两项计算。",
                                          "First stage. Enter a factor from 1 to 2, such as 1.5. Leave blank to calculate from the other two values."), blank: auto),
            BCDGameSetting(id: FX.spatial, title: deckText("空域倍率", "Spatial Scale"), kind: .text(prompt: "1.00 – 2.00"), value: draft.spatial,
                           note: deckText("只调整分级超分的第二段，纯空域超分的设置会保留。设为 1 可跳过这一步，留空可按屏幕大小自动计算。",
                                          "Controls only the second stage. Your standalone spatial setting stays saved. Set this to 1 to skip this stage, or leave it blank to match the screen automatically."), blank: auto)
        ]
    }
}
