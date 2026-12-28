// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// The first release stored explanations as Chinese prose. Keep the original
/// wire format across languages. Interpret only known, complete app messages
/// in the reason field, never player text, game names or arbitrary log lines.
enum DeckTuneReason: CaseIterable {
    case lowPowerAtLaunch, hotAtLaunch, fexChanged, fexBaselineFailed, fexFailed
    case fexUnverified, fexEnvironmentChanged, fexKept, fexCanceled, noFrameData
    case fexCapped, fexMeasured, fexReverted, fexConfirm, fexAccepted
    case differentSettings, differentDurations, longerStalls, peakMemory, regression
    case smallGain, lowFell, smallAverageGain, averageFell, smallLowGain
    case interrupted, lowPower, hot, tooShort, invalidTiming
    case frequentStalls, unfinished, differentBuild, reported, problem
    case revertTrial, disableChanges, compatibility, graphicsChanged, notApplied
    case unverified, recordScene, noFrames, baseline, noChange
    case kept, confirm, accepted, paused

    var archived: String { message(in: .chinese) }

    static func display(_ stored: String, in language: DeckLanguage = .current) -> String {
        guard language == .english else { return stored }
        if let reason = allCases.first(where: { $0.archived == stored }) {
            return reason.message(in: language)
        }
        for ending in [Self.paused, .fexCanceled, .fexReverted, .revertTrial, .disableChanges]
        where stored.hasSuffix(ending.archived) {
            let text = stored.dropLast(ending.archived.count)
            if let cause = allCases.first(where: { $0.archived == text }) {
                return cause.message(in: language) + ending.message(in: language)
            }
        }
        return stored
    }

    private func message(in language: DeckLanguage) -> String {
        switch self {
        case .lowPowerAtLaunch:
            deckText("启动时处于低电量模式，未加载性能设置。",
                     "Low Power Mode was on at launch. Performance settings weren’t applied.", in: language)
        case .hotAtLaunch:
            deckText("启动时设备温度较高，未加载性能设置。",
                     "The device was hot at launch. Performance settings weren’t applied.", in: language)
        case .fexChanged:
            deckText("实验记录已变化，已取消 FEX 调整。",
                     "The test record changed. The FEX change was canceled.", in: language)
        case .fexBaselineFailed:
            deckText("未开启 FEX 实验的对照也出现异常，已停用性能修改并保留记录。",
                     "The baseline run also had a problem with FEX off. Performance changes were disabled and history was kept.", in: language)
        case .fexFailed:
            deckText("本次运行异常或已标记问题，已撤回 FEX 调整。",
                     "This run failed or you reported a problem. The FEX change was reverted.", in: language)
        case .fexUnverified:
            deckText("未确认本次配置与转译器状态，已取消 FEX 调整。",
                     "Couldn’t confirm the settings and translator state. The FEX change was canceled.", in: language)
        case .fexEnvironmentChanged:
            deckText("其他 FEX 开关的生效状态已变化，已取消实验。",
                     "Other active FEX settings changed. The test was canceled.", in: language)
        case .fexKept:
            deckText("本次沿用已验证的 FEX 设置。",
                     "This run used the verified FEX settings.", in: language)
        case .fexCanceled:
            deckText(" 连续两次无法比较，已取消 FEX 调整。",
                     " Two runs in a row couldn’t be compared. The FEX change was canceled.", in: language)
        case .noFrameData:
            deckText("未取得所选采样方式的帧数据。",
                     "No frame data for the selected sampling method.", in: language)
        case .fexCapped:
            deckText("已接近帧率上限，已取消 FEX 调整。",
                     "The frame rate is near its cap. The FEX change was canceled.", in: language)
        case .fexMeasured:
            deckText("已测量此前配置。请确认是否试用这一项。",
                     "Previous settings measured. Confirm to try this change.", in: language)
        case .fexReverted:
            deckText(" 已撤回 FEX 调整。",
                     " The FEX change was reverted.", in: language)
        case .fexConfirm:
            deckText("首次达标。请确认复测，仍与开启实验前的对照比较。",
                     "The first test met the goal. Confirm the retest against the same baseline.", in: language)
        case .fexAccepted:
            deckText("连续两次达标，已为本游戏保留该项。",
                     "Met the goal twice in a row. Kept for this game.", in: language)
        case .differentSettings:
            deckText("采样方式、帧率上限或帧生成状态不同。",
                     "Sampling method, FPS cap or frame generation differed.", in: language)
        case .differentDurations:
            deckText("两次有效时长相差过大，请用相近时长复测。",
                     "Active play times were too different. Retest with similar durations.", in: language)
        case .longerStalls:
            deckText("长停顿占比增加超过 4 个百分点。",
                     "Time spent in long pauses rose by more than 4 percentage points.", in: language)
        case .peakMemory:
            deckText("峰值内存明显增加且已接近上限。",
                     "Peak memory rose significantly and is near the limit.", in: language)
        case .regression:
            deckText("平均帧率或低帧下降超过 3%。",
                     "Average FPS or 1% low fell by more than 3%.", in: language)
        case .smallGain:
            deckText("综合收益未达到 5%。",
                     "Combined improvement was below 5%.", in: language)
        case .lowFell:
            deckText("低帧下降超过 5%。",
                     "1% low fell by more than 5%.", in: language)
        case .smallAverageGain:
            deckText("平均帧率提升未达到 5%。",
                     "Average FPS improved by less than 5%.", in: language)
        case .averageFell:
            deckText("平均帧率下降超过 4%。",
                     "Average FPS fell by more than 4%.", in: language)
        case .smallLowGain:
            deckText("低帧提升未达到 8%。",
                     "1% low improved by less than 8%.", in: language)
        case .interrupted:
            deckText("采样中断或中途改过设置，请保持相同设置重测。",
                     "Sampling stopped or settings changed. Use the same settings and try again.", in: language)
        case .lowPower:
            deckText("本次用过低电量模式。关闭后再对比。",
                     "Low Power Mode was on. Turn it off before comparing runs.", in: language)
        case .hot:
            deckText("设备温度较高或状态未知，冷却后再测。",
                     "The device was hot or its thermal state was unavailable. Let it cool and retest.", in: language)
        case .tooShort:
            deckText("有效画面不足 45 秒或 300 帧，请多玩一会儿。",
                     "Less than 45 seconds of active play or fewer than 300 frames. Play a little longer.", in: language)
        case .invalidTiming:
            deckText("帧时间统计异常，未纳入对比。",
                     "Invalid frame timing data. This run was excluded.", in: language)
        case .frequentStalls:
            deckText("长停顿占比过高，建议用指定场景排除加载时间。",
                     "Long pauses dominated the sample. Sample a scene to exclude loading time.", in: language)
        case .unfinished:
            deckText("上次性能试验未完成分析，已停用所有性能改动。",
                     "Analysis of the last test didn’t finish. All performance changes were disabled.", in: language)
        case .differentBuild:
            deckText("FEX 构建或设置已变化，已取消实验。",
                     "The FEX build or settings changed. The test was canceled.", in: language)
        case .reported:
            deckText("你标记了运行异常",
                     "You reported a problem", in: language)
        case .problem:
            deckText("本次运行异常",
                     "The game had a problem", in: language)
        case .revertTrial:
            deckText("，已撤回试验并暂停探索。下次使用此前配置。",
                     ". The change was reverted and testing paused. The next run will use your previous settings.", in: language)
        case .disableChanges:
            deckText("，已停用全部性能改动。",
                     ". All performance changes were disabled.", in: language)
        case .compatibility:
            deckText("优先处理兼容性问题，本次不参与性能对比。",
                     "Compatibility fixes take priority. This run was excluded.", in: language)
        case .graphicsChanged:
            deckText("图形路径已变化，下次用原配置重新测量。",
                     "The graphics path changed. The next run will remeasure the original settings.", in: language)
        case .notApplied:
            deckText("未确认这项设置生效，已跳过。",
                     "Couldn’t confirm this change took effect. Skipped.", in: language)
        case .unverified:
            deckText("未确认原组合生效，下次重新建立基准。",
                     "Couldn’t verify the original settings. The next run will set a new baseline.", in: language)
        case .recordScene:
            deckText("请在游戏菜单中开始场景采样，并完成 45 秒测试。",
                     "Start a scene sample in the game menu and complete the 45-second test.", in: language)
        case .noFrames:
            deckText("本次没有可用的原生帧数据。",
                     "No native frame data was available.", in: language)
        case .baseline:
            deckText("已记录原配置。请在同一场景、相同画质下对比。",
                     "Original settings recorded. Use the same scene and graphics settings for comparisons.", in: language)
        case .noChange:
            deckText("本次未试用新设置。",
                     "No new settings were tested.", in: language)
        case .kept:
            deckText("本次沿用已验证组合。",
                     "This run used verified settings.", in: language)
        case .confirm:
            deckText("首次达到目标。需要再测一次，两次都改善才保留。",
                     "The first test met the goal. Retest to confirm the improvement.", in: language)
        case .accepted:
            deckText("连续两次达到目标，已加入本游戏的临时启动配置。",
                     "Met the goal twice in a row. Added to this game’s temporary launch settings.", in: language)
        case .paused:
            deckText(" 连续两次无法比较，已暂停探索。",
                     " Two runs in a row couldn’t be compared. Testing was paused.", in: language)
        }
    }
}
