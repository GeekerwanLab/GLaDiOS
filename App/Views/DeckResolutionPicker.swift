// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The first choice is a policy. Every other choice pins an exact Windows
/// desktop size, even when it happens to match the current device today.
enum DeckResolutionPicker {
    static func setting(_ value: String, metalFX: Bool) -> BCDGameSetting {
        let groups = ResolutionChoices.groups()
        let current = ResolutionChoices.defaultValue.replacingOccurrences(of: "x", with: " × ")
        var sizes = [BCDGameChoice(value: DeckDisplayPolicy.followPanel,
                                   label: deckText("自动匹配本机 · ", "Match Device · ") + current, group: deckText("跟随设备", "Follow Device"))]
        for group in groups {
            let title = shape(group.title)
            sizes += group.choices.map { BCDGameChoice(value: $0.value, label: name($0), group: title) }
        }
        if let fx = ResolutionChoices.metalFX(in: groups), metalFX || value == fx.value {
            sizes.append(BCDGameChoice(value: fx.value, label: name(fx), group: deckText("其他尺寸", "Other Sizes")))
        }
        if !sizes.contains(where: { $0.value == value }),
           let saved = ResolutionChoices.extra(value, in: groups, note: "saved") {
            sizes.append(BCDGameChoice(value: value, label: name(saved), group: deckText("其他尺寸", "Other Sizes")))
        }
        return BCDGameSetting(id: "resolution", title: deckText("分辨率", "Resolution"), kind: .choice(sizes), value: value,
                              defaultValue: DeckDisplayPolicy.followPanel,
                              note: deckText("自动匹配本机按屏幕比例设置 Windows 虚拟显示器，换设备后会重新计算。选择具体尺寸可锁定分辨率。游戏自身设置或超分方案可能改变实际画面。",
                                      "Match Device sets the Windows virtual display to the screen’s aspect ratio and recalculates it when you change devices. Select a size to lock the resolution. In-game settings or upscaling may change the final image."))
    }

    private static func name(_ choice: ResolutionChoices.Choice) -> String {
        let notes = ["light": deckText("轻量", "Lightweight"), "≈1080p": deckText("约 1080p", "About 1080p"), "native": deckText("原生", "Native"), "720 lines": deckText("720 行", "720 lines"),
                     "for MetalFX 1.5×": deckText("适合 MetalFX 1.5×", "For MetalFX 1.5×"), "saved": deckText("原有设置", "Previous Setting"), "default": deckText("设备推荐", "Recommended")]
        let size = "\(choice.w) × \(choice.h)"
        guard let key = choice.label.components(separatedBy: " · ").last, let label = notes[key] else { return size }
        return size + " · " + label
    }

    private static func shape(_ title: String) -> String {
        let parts = ["This screen's shape": deckText("本机屏幕比例", "Screen Aspect Ratio"), "16:9 widescreen": deckText("16:9 宽屏", "16:9 Widescreen"),
                     "4:3 classic": deckText("4:3 经典", "4:3 Classic"), "fills this screen": deckText("铺满屏幕", "Full Screen"),
                     "bars above and below": deckText("上下有黑边", "Bars Above and Below"), "bars at the sides": deckText("两侧有黑边", "Bars on Both Sides")]
        return title.components(separatedBy: " · ").map { parts[$0] ?? $0 }.joined(separator: " · ")
    }
}
