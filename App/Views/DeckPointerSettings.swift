// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI

extension DeckPointerStyle {
    static var disabledHint: String {
        deckText("触控已停用。请在「操控 › 手势与触控外观」中将「隐藏手柄后触摸模拟鼠标」设为「始终」。",
                 "Touch as mouse is off. In Controls › Gestures & Touch Appearance, set “Use Touch as Mouse When Controller Is Hidden” to Always.")
    }

    static var settingsHint: String {
        deckText("在游戏菜单的「操控 › 触控方案」中选择预设，或复制到「自定义」后调节手势与灵敏度。每款游戏单独保存。",
                 "Open Controls › Touch Profiles in the game menu. Choose a preset or copy it to Custom to adjust gestures and sensitivity. Changes are saved per game.")
    }

    var title: String {
        switch self {
        case .standard: deckText("原有操作", "Original")
        case .rts: deckText("即时战略 · RTS", "Strategy · RTS")
        case .crpg: deckText("角色扮演 · CRPG", "CRPG")
        case .novel: deckText("视觉小说", "Visual Novel")
        case .cards: deckText("卡牌与桌游", "Cards & Board Games")
        case .builder: deckText("建造经营", "Building Sims")
        case .adventure: deckText("点击冒险", "Point & Click")
        case .tactics: deckText("回合制战棋", "Turn-Based Tactics")
        case .action: deckText("点击移动", "Click to Move")
        case .survival: deckText("幸存者类", "Survivors")
        case .inventory: deckText("菜单与背包", "Menus & Inventory")
        case .custom: deckText("自定义", "Custom")
        case .grid: deckText("格子解谜", "Grid Puzzles")
        }
    }

    var symbol: String {
        switch self {
        case .standard: "cursorarrow"
        case .rts: "rectangle.dashed"
        case .crpg: "map"
        case .novel: "book"
        case .cards: "suit.spade"
        case .builder: "building.2"
        case .adventure: "magnifyingglass"
        case .tactics: "checkerboard.rectangle"
        case .action: "cursorarrow.click"
        case .survival: "figure.run"
        case .inventory: "backpack"
        case .custom: "pencil.and.outline"
        case .grid: "square.grid.3x3"
        }
    }

    var guide: String {
        switch self {
        case .standard:
            deckText("沿用游戏原来的指针和手势设置。", "Use the game’s original pointer and gesture settings.")
        case .rts:
            deckText("轻点选择，单指拖动框选。长按或双指轻点下令，双指拖动用方向键移地图，捏合缩放。",
                     "Tap to select or drag a selection box. Hold or tap with two fingers to give orders. Drag two fingers to pan with arrow keys. Pinch to zoom.")
        case .crpg:
            deckText("点地移动，点目标互动。滑动只预览，松手不会行动。长按至圆环填满，松手点右键或拖动物品。双指轻点也可点右键，拖动、旋转或捏合控制镜头。",
                     "Tap to move or interact. Slide to preview without clicking. Hold until the ring fills, then lift to right-click or drag an item. Tap with two fingers to right-click, or pan, twist and pinch to control the camera.")
        case .novel:
            deckText("轻点推进或选择分支，长按发送右键。上划回看，下划向前翻，每次只滚一格。双指轻点发送空格。",
                     "Tap to advance or choose a reply. Hold to right-click. Swipe up for history or down to go forward, one wheel step at a time. Tap with two fingers for Space.")
        case .cards:
            deckText("轻点选牌，直接拖动出牌。长按后滑动可逐张查看。双指轻点发送右键，上下拖动可滚动列表。",
                     "Tap to select a card or drag to play it. Hold and slide to inspect cards. Tap with two fingers to right-click or drag up and down to scroll.")
        case .builder:
            deckText("轻点放置，单指拖动铺路。长按或双指轻点发送右键。双指拖动模拟按住鼠标中键平移，捏合缩放。",
                     "Tap to place or drag to lay roads. Hold or tap with two fingers to right-click. Drag two fingers to pan with the middle button. Pinch to zoom.")
        case .adventure:
            deckText("轻点互动，滑动寻找线索，长按发送右键。双指轻点发送 Esc，上下拖动可滚动列表。",
                     "Tap to interact, slide to find clues and hold to right-click. Tap with two fingers for Esc or drag up and down to scroll.")
        case .tactics:
            deckText("轻点选择，长按查看，拖动用中键平移地图。双指轻点右键，左右划发送 Q 或 E，上划 Tab，下划 Esc。捏合缩放。",
                     "Tap to select, hold to inspect or drag to pan with the middle button. Tap with two fingers to right-click. Swipe two fingers left or right for Q or E, up for Tab or down for Esc. Pinch to zoom.")
        case .action:
            deckText("轻点移动或攻击，按住或拖动持续按左键。双指轻点或拖动使用右键，抬手松开。",
                     "Tap to move or attack. Hold or drag to keep the left button down. Tap or drag with two fingers for the right button. Lift to release.")
        case .survival:
            deckText("从任意位置拖动，用 WASD 跟随手指移动。可斜走，回到起点或抬手即停。轻点选择升级，双指轻点发送 Esc，双指滑动查看提示。",
                     "Drag anywhere to move with WASD, including diagonally. Return to the start or lift to stop. Tap to select upgrades. Tap two fingers for Esc or slide both to inspect.")
        case .inventory:
            deckText("轻点选择，上下滑动滚动列表。先长按再拖动物品。双指轻点发送右键，双指滑动只移动光标。",
                     "Tap to select and scroll with one finger. Hold before dragging an item. Tap two fingers to right-click or slide both to hover.")
        case .custom:
            deckText("初始只启用轻点左键。点下方的手势自由绑定，或从其他方案复制后再改。",
                     "Start with just tap to left-click. Assign gestures below or copy another profile and edit it here.")
        case .grid:
            deckText("上下左右划动，抬手时按一次对应的方向键。单指轻点或长按无操作。双指轻点发送回车。",
                     "Swipe in any of four directions. Lifting your finger sends one arrow key press. A tap or hold does nothing. Tap with two fingers for Enter.")
        }
    }
}

private extension DeckPointerGesture {
    var title: String {
        switch self {
        case .tap: deckText("轻点", "Tap")
        case .hold: deckText("长按", "Hold")
        case .drag: deckText("单指拖动", "Drag")
        case .twoTap: deckText("双指轻点", "Two-Finger Tap")
        case .twoDrag: deckText("双指拖动", "Two-Finger Drag")
        case .up: deckText("上划", "Swipe Up")
        case .down: deckText("下划", "Swipe Down")
        case .left: deckText("左划", "Swipe Left")
        case .right: deckText("右划", "Swipe Right")
        }
    }

    var symbol: String {
        switch self {
        case .tap: "hand.tap"
        case .hold: "hand.tap.fill"
        case .drag: "hand.draw"
        case .twoTap: "hand.tap"
        case .twoDrag: "arrow.up.and.down.and.arrow.left.and.right"
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .left: "arrow.left"
        case .right: "arrow.right"
        }
    }
}

extension DeckPointerAction {
    var title: String {
        switch self {
        case .left: deckText("鼠标左键", "Left Button")
        case .right: deckText("鼠标右键", "Right Button")
        case .middle: deckText("鼠标中键", "Middle Button")
        case .shiftLeft: deckText("Shift + 左键", "Shift + Left")
        case .shiftRight: deckText("Shift + 右键", "Shift + Right")
        case .hover: deckText("只移动光标", "Hover")
        case .contextDrag: deckText("松手右键，拖动左键", "Release to Right-Click, Drag with Left")
        case .wheelUp: deckText("滚轮向上", "Wheel Up")
        case .wheelDown: deckText("滚轮向下", "Wheel Down")
        case .space: deckText("空格", "Space")
        case .enter: deckText("回车", "Enter")
        case .escape: "Esc"
        case .tab: "Tab"
        case .pageUp: deckText("上一页", "Page Up")
        case .pageDown: deckText("下一页", "Page Down")
        case .alt: deckText("按住 Alt", "Hold Alt")
        case .control: deckText("按住 Ctrl", "Hold Ctrl")
        case .arrows: deckText("方向键平移", "Pan · Arrows")
        case .wasd: deckText("WASD 平移", "Pan · WASD")
        case .moveArrows: deckText("方向键移动", "Move · Arrows")
        case .moveWASD: deckText("WASD 移动", "Move · WASD")
        case .scroll: deckText("连续滚动", "Scroll")
        case .swipes: deckText("分方向划动", "Swipe Actions")
        case .shortcut: deckText("键盘与组合键", "Keys & Shortcuts")
        case .off: deckText("无操作", "No Action")
        }
    }
}

private extension DeckPointerShortcut.Modifier {
    var title: String {
        switch self {
        case .none: deckText("无", "None")
        case .shift: "Shift"
        case .control: "Ctrl"
        case .alt: "Alt"
        }
    }
}

private extension DeckPointerShortcut {
    var title: String {
        let label: String
        switch key {
        case 0x25: label = "←"
        case 0x26: label = "↑"
        case 0x27: label = "→"
        case 0x28: label = "↓"
        case 0x70...0x7B: label = "F\(key - 0x70 + 1)"
        default: label = UnicodeScalar(Int(key)).map(String.init) ?? ""
        }
        return modifier == .none ? label : modifier.title + " + " + label
    }
}

private extension DeckPointerMap {
    var usesScroll: Bool { self[.drag] == .scroll || self[.twoDrag] == .scroll }

    var visibleGestures: [DeckPointerGesture] {
        if self[.drag] == .swipes || self[.twoDrag] == .swipes { return DeckPointerGesture.allCases }
        return [.tap, .hold, .drag, .twoTap, .twoDrag]
    }

    func gestureName(_ gesture: DeckPointerGesture) -> String {
        guard self[.drag] != .swipes, self[.twoDrag] == .swipes else { return gesture.title }
        switch gesture {
        case .up: return deckText("双指上划", "Two-Finger Swipe Up")
        case .down: return deckText("双指下划", "Two-Finger Swipe Down")
        case .left: return deckText("双指左划", "Two-Finger Swipe Left")
        case .right: return deckText("双指右划", "Two-Finger Swipe Right")
        default: return gesture.title
        }
    }

    func bindingName(_ gesture: DeckPointerGesture) -> String {
        shortcut(gesture)?.title ?? self[gesture].title
    }
}

extension DeckPointerProfile {
    /// Reuse the editor's names, including the actual key chosen by the player.
    /// The legacy finger guide applies only when using the original input mode.
    var gestureHelp: [String] {
        guard style != .standard else { return [] }
        let current = map
        var lines = current.visibleGestures.map { current.gestureName($0) + " · " + current.bindingName($0) }
        if current.pinch {
            lines.append(current.reverse ? deckText("捏合缩放 · 反向", "Pinch to Zoom · Reversed")
                                        : deckText("捏合缩放", "Pinch to Zoom"))
        }
        if let twist = current.twist {
            lines.append(twist == .qe ? deckText("双指旋转 · 左 Q，右 E", "Twist · Left Q, Right E")
                                       : deckText("双指旋转 · 左 E，右 Q", "Twist · Left E, Right Q"))
        }
        if current.sidebar != nil { lines.append(Self.sidebarHelp) }
        if current.usesScroll {
            lines.append(current.scrollsWithFinger ? deckText("列表跟手滚动", "Scroll Content with Finger")
                                                   : deckText("上划列表发送滚轮向上", "Swipe Up to Scroll the Wheel Up"))
        }
        if current.usesCameraKeys && current.reversePan {
            lines.append(deckText("镜头跟随手指方向移动。", "The camera moves in the direction of your drag."))
        }
        if current.usesCameraKeys && current.stopPanAtRest == true {
            lines.append(deckText("手指停住时，镜头停止平移。", "Panning stops when your fingers stop moving."))
        }
        return lines
    }

    static var sidebarHelp: String {
        deckText("隐藏手柄后，按住「高亮」找物品。滑动瞄准，从「确认」键滑动可微调，松手不会点击。点「确认」执行。轻点「取消」发 Esc，长按发右键。展开「更多」，轻点「队伍」对照装备，长按打开个人背包。打开队伍、背包或地图后，辅助键会收回一列，点「取消」返回。长按空格再松手可跳过对白或结束回合。长按「更多」可收起，拖动它或加号可换边。",
                 "Hide the controller and hold Reveal to find items. Slide to aim. Drag from Confirm to fine-tune, then lift without clicking. Tap Confirm to act. Tap Cancel for Esc or hold it to right-click. In More, tap Party to compare gear or hold for personal inventory. Opening the party, inventory or map folds shortcuts back to one column. Tap Cancel to go back. Hold and release Space to skip dialogue or end a turn. Hold More to hide. Drag More or + to switch sides.")
    }
}

#if !IDECK_MAC_LAB
struct DeckTouchProfileExpanded: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct DeckPointerDisclosure: View {
    let prefix: String?
    let controller: Bool
    let allowed: Bool
    @ObservedObject var preferences = DeckPointerPreferences.shared
    var windows = true
    let hidePad: () -> Void
    @State private var expanded = false
    @State private var revealChoices = false
    @Environment(\.deckPointerScroll) private var scroller
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                expanded.toggle()
                // The heading can sit on the last visible line of a phone
                // in landscape, with every choice still below the fold.
                if expanded, vertical == .compact { revealChoices.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Label(deckText("触控方案", "Touch Profiles"), systemImage: "hand.tap").font(.headline)
                    Spacer(minLength: 2)
                    Text(preferences.profile.style.title).foregroundStyle(DeckInk.active).font(.subheadline)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.bold())
                }
                .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(DeckPress())
            .accessibilityIdentifier("session.pointer.settings")
            .accessibilityHint(deckText("设置点按、框选、镜头和翻页手势。", "Set tap, selection, camera and reading gestures."))
            .bcdTouchFocus(prefix, "pointer") { expanded.toggle() }
            .preference(key: DeckTouchProfileExpanded.self, value: expanded)
            .onChange(of: revealChoices) { _, _ in
                guard let prefix else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    scroller?.scrollTo(prefix + ".pointer", anchor: .top)
                }
            }
            if expanded {
                DeckPointerSettings(preferences: preferences, prefix: prefix, controller: controller,
                                    allowed: allowed, windows: windows, hidePad: hidePad)
            }
        }
    }
}
#endif

extension EnvironmentValues {
    @Entry var deckPointerScroll: ScrollViewProxy? = nil
}

struct DeckPointerSettings: View {
    private enum Target { case practice, confirmation }
    @Environment(\.deckPointerScroll) private var scroller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reveal = 0
    @ObservedObject var preferences: DeckPointerPreferences
    var prefix: String?
    let controller: Bool
    var allowed = true
    let windows: Bool
    let hidePad: () -> Void
    @State private var editing: DeckPointerGesture?
    @State private var keyboard = false
    @State private var modifier = DeckPointerShortcut.Modifier.none
    @State private var advanced = false
    @State private var confirmingCopy = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var style: DeckPointerStyle { preferences.profile.style }
    private var map: DeckPointerMap { preferences.profile.map }
    private var modified: Bool { map != .preset(style) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) {
                pair { preset(.standard); preset(.rts) }
                pair { preset(.crpg); preset(.novel) }
                pair { preset(.cards); preset(.builder) }
                pair { preset(.adventure); preset(.grid) }
                pair { preset(.tactics); preset(.action) }
                pair { preset(.survival); preset(.inventory) }
                customControls
            }
            if !allowed {
                note(DeckPointerStyle.disabledHint, warning: true)
            } else if controller {
                note(deckText("选择触控方案会隐藏手柄。点悬浮栏的手柄图标即可切回，原布局会保留。",
                              "Choosing a touch profile hides the controller. Tap the controller on the floating bar to bring back your layout."))
            }
            if !map.sameActions(as: .preset(style)) {
                note(deckText("已自定义。双指轻点瞄准先落下的手指，按住的键会在抬手时松开。",
                              "Customized. Two-finger taps target the first finger. Held buttons release when you lift."))
            } else {
                note(style.guide)
            }
            if style != .standard {
                DeckPointerTrial(style: style, map: map)
                    .id(style)
                    .id(Target.practice)
                bindings
                setting(deckText("捏合缩放", "Pinch to Zoom"), "pinch", map.pinch) { $0.map.pinch.toggle() }
                if style == .crpg || style == .custom {
                    setting(deckText("双指旋转镜头 · Q/E", "Twist to Rotate · Q/E"), "twist", map.twist != nil) {
                        $0.map.twist = $0.map.twist == nil ? .qe : nil
                    }
                    if map.twist != nil {
                        setting(deckText("反转旋转方向", "Reverse Rotation"), "reverseTwist", map.twist == .eq) {
                            $0.map.twist = $0.map.twist == .eq ? .qe : .eq
                        }
                    }
                    setting(deckText("CRPG 辅助键", "CRPG Shortcuts"), "sidebar", map.sidebar != nil) {
                        $0.map.sidebar = $0.map.sidebar == nil ? .right : nil
                    }
                    if map.sidebar != nil {
                        setting(deckText("辅助键放在左侧", "Shortcuts on the Left"), "sidebarLeft", map.sidebar == .left) {
                            $0.map.sidebar = $0.map.sidebar == .left ? .right : .left
                        }
                        note(DeckPointerProfile.sidebarHelp)
                    }
                }
                button("adjust", { advanced.toggle() }) {
                    HStack {
                        Label(deckText("手势灵敏度", "Gesture Sensitivity"), systemImage: "slider.horizontal.3")
                        Spacer()
                        Image(systemName: advanced ? "chevron.up" : "chevron.down").font(.caption)
                    }
                }
                if advanced {
                    slider(deckText("长按时间", "Hold Duration"), "holdMS", \.holdMS, 200...850, 50)
                    slider(deckText("拖动起始距离", "Drag Threshold"), "threshold", \.threshold, 4...24, 1)
                    if map.pinch || map.usesScroll {
                        slider(deckText("每格滚动距离", "Travel per Wheel Step"), "wheelStep", \.wheelStep, 8...50, 2)
                    }
                    if map.usesCameraKeys {
                        setting(deckText("反转镜头平移", "Reverse Camera Pan"), "reversePan", map.reversePan) { $0.map.reversePan.toggle() }
                        note(deckText("默认拖动地图。反转后，手指向右拖，镜头向右移。",
                                      "Drag the map by default. Turn this on to move the camera in the direction of your drag."))
                        setting(deckText("手指停住时停止平移", "Stop Panning at Rest"), "stopPan", map.stopPanAtRest == true) {
                            $0.map.stopPanAtRest = $0.map.stopPanAtRest == true ? nil : true
                        }
                        note(deckText("关闭后，拖动并按住可持续平移镜头。",
                                      "Turn off to keep panning while you hold after a drag."))
                    }
                    if map.pinch {
                        setting(deckText("反转捏合缩放", "Reverse Pinch to Zoom"), "reverse", map.reverse) { $0.map.reverseZoom() }
                    }
                    if map.usesScroll {
                        setting(deckText("列表跟手滚动", "Scroll Content with Finger"), "naturalScroll", map.scrollsWithFinger) {
                            $0.map.scrollsWithFinger.toggle()
                        }
                        note(deckText("开启时，上推列表可查看下方内容。关闭时，上划发送滚轮向上。",
                                      "Turn on to push the list up and see items below. Turn off to send Wheel Up when swiping up."))
                    }
                    note(deckText("容易误拖时增大起始距离。", "Increase the threshold to prevent accidental drags."))
                }
            }
            if windows {
                Divider().overlay(DeckInk.line)
                setting(deckText("切换时保留手柄连接", "Keep Controller Connected"), "keep", preferences.profile.keepPad) {
                    $0.keepPad.toggle()
                }
                note(deckText("切到触控时松开按键，保留已连接的虚拟手柄，减少重连。手柄映射为键鼠时无效。若游戏始终显示手柄提示，请关闭。",
                              "Switching to touch releases held buttons and keeps the controller connected unless it maps to keyboard and mouse. Turn this off if the game stays in controller mode."))
                if style != .standard {
                    note(deckText("方案接管手指操作。选「原有操作」可恢复原来的指针、瞄准和自定义手势。",
                                  "This profile handles finger input. Select Original to restore your pointer, aim and custom gestures."))
                }
            }
            note(deckText("按游戏自动保存。实际操作取决于游戏键位。", "Saved for this game. Actions depend on the game’s bindings."))
            if modified {
                button("reset", { editing = nil; preferences.update { $0.reset() } }) {
                    Label(deckText("还原当前方案", "Reset This Profile"), systemImage: "arrow.counterclockwise")
                        .foregroundStyle(DeckInk.active)
                }
            }
        }
        .padding(12)
        .foregroundStyle(DeckInk.shell)
        .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 16))
        #if !IDECK_MAC_LAB
        .background {
            if !modified, let prefix {
                BCDTouchFocusClaim(id: prefix + ".pointer." + style.rawValue, onlyIfLost: true)
            }
        }
        #endif
        .transaction { $0.animation = nil }
        .onChange(of: reveal) { _, _ in
            // Only a touch selection should scroll away from the preset grid.
            // The controller owns its own focus and must be able to browse it.
            let target = confirmingCopy ? Target.confirmation : Target.practice
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                scroller?.scrollTo(target, anchor: .bottom)
            }
        }
    }

    private func pair<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout { content() }
    }

    private func note(_ text: String, warning: Bool = false) -> some View {
        Text(verbatim: text).font(.footnote)
            .foregroundStyle(warning ? DeckInk.warning : DeckInk.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var customControls: some View {
        pair {
            preset(.custom)
            if style != .standard && style != .custom {
                button("copy", {
                    editing = nil
                    let saved = preferences.profile.map(for: .custom)
                    if saved != .preset(.custom) && saved != map { confirmingCopy = true }
                    else { copyToCustom() }
                }, revealPractice: true) {
                    Label(deckText("复制到自定义", "Copy to Custom"), systemImage: "doc.on.doc")
                        .font(.subheadline.bold()).foregroundStyle(DeckInk.active)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        #if !IDECK_MAC_LAB
        .background {
            if let prefix {
                if confirmingCopy {
                    BCDTouchFocusClaim(id: prefix + ".pointer.confirm.cancel")
                } else if style == .custom {
                    BCDTouchFocusClaim(id: prefix + ".pointer.custom", onlyIfLost: true)
                } else if style != .standard {
                    BCDTouchFocusClaim(id: prefix + ".pointer.copy", onlyIfLost: true)
                }
            }
        }
        #endif
        if confirmingCopy {
            note(deckText("替换本游戏的自定义手势和灵敏度？来源方案保持不变。",
                          "Replace this game’s custom gestures and sensitivity? The source profile stays unchanged."), warning: true)
            pair {
                button("confirm.cancel", { confirmingCopy = false }) {
                    Text(deckText("取消", "Cancel"))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 10))
                }
                button("confirm.replace", copyToCustom, revealPractice: true) {
                    Text(deckText("替换自定义", "Replace Custom"))
                        .foregroundStyle(DeckInk.warning)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .id(Target.confirmation)
        }
    }

    private func copyToCustom() {
        confirmingCopy = false
        editing = nil
        preferences.update { $0.copyToCustom() }
        hidePad()
    }

    private func preset(_ choice: DeckPointerStyle) -> some View {
        let selected = choice == style
        return button(choice.rawValue, {
            editing = nil
            confirmingCopy = false
            preferences.update { $0.style = choice }
            if choice != .standard { hidePad() }
        }, revealPractice: choice != .standard) {
            HStack(spacing: 6) {
                Image(systemName: choice.symbol)
                Text(choice.title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.bold())
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? DeckInk.onAccent : DeckInk.shell)
            .background(selected ? DeckInk.active : DeckInk.base, in: RoundedRectangle(cornerRadius: 11))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(preferences.profile.map(for: choice).sameActions(as: .preset(choice))
                           ? choice.guide : deckText("使用已保存的自定义手势。", "Use your saved gesture bindings."))
    }

    private var bindings: some View {
        VStack(spacing: 2) {
            ForEach(map.visibleGestures, id: \.self) { binding($0) }
        }
    }

    @ViewBuilder private func binding(_ gesture: DeckPointerGesture) -> some View {
        let open = editing == gesture
        let title = map.gestureName(gesture)
        let label = map.bindingName(gesture)
        button(gesture.rawValue, {
            // A controller action can outlive the render that registered it.
            editing = editing == gesture ? nil : gesture
            let shortcut = preferences.profile.map.shortcut(gesture)
            keyboard = shortcut != nil
            modifier = shortcut?.modifier ?? .none
        }) {
            HStack(spacing: 7) {
                Image(systemName: gesture.symbol).foregroundStyle(DeckInk.muted).frame(width: 20)
                Text(title)
                Spacer(minLength: 3)
                Text(label).foregroundStyle(DeckInk.active).multilineTextAlignment(.trailing)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption)
            }
        }
        .accessibilityLabel(title).accessibilityValue(label)
        #if !IDECK_MAC_LAB
        .background {
            if !open, let prefix {
                BCDTouchFocusClaim(id: prefix + ".pointer." + gesture.rawValue, onlyIfLost: true)
            }
        }
        #endif
        if open {
            let options = gesture.choices.filter { $0 != .shortcut }
            VStack(spacing: 6) {
                if gesture == .twoTap {
                    note(deckText("先用一根手指瞄准，再用另一根手指轻点。", "Aim with the first finger, then tap with the second."))
                }
                if gesture.choices.contains(.shortcut) {
                    button(gesture.rawValue + ".keys", { keyboard.toggle() }) {
                        Label(keyboard ? deckText("返回常用动作", "Back to Common Actions") : DeckPointerAction.shortcut.title,
                              systemImage: keyboard ? "chevron.left" : "keyboard")
                            .foregroundStyle(DeckInk.active)
                    }
                }
                if keyboard {
                    keyPicker(gesture)
                } else {
                    ForEach(0..<((options.count + 1) / 2), id: \.self) { row in
                        pair {
                            option(options[row * 2], for: gesture)
                            if row * 2 + 1 < options.count { option(options[row * 2 + 1], for: gesture) }
                        }
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }

    private func keyPicker(_ gesture: DeckPointerGesture) -> some View {
        let previous = map.shortcut(gesture)
        let keys = DeckPointerShortcut.letters + DeckPointerShortcut.arrows +
            DeckPointerShortcut.numbers + DeckPointerShortcut.functions
        let columns = typeSize.isAccessibilitySize ? 3 : 5
        let id = gesture.rawValue + "."
        return VStack(alignment: .leading, spacing: 6) {
            note(deckText("可先选一个修饰键。点下方按键即可绑定。", "Choose an optional modifier, then a key to bind it."))
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
            layout {
                ForEach(DeckPointerShortcut.Modifier.allCases, id: \.rawValue) { item in
                    keyTile(id + "modifier\(item.rawValue)", item.title, selected: item == modifier) { modifier = item }
                }
            }
            Divider().overlay(DeckInk.line)
            ForEach(0..<((keys.count + columns - 1) / columns), id: \.self) { row in
                HStack(spacing: 5) {
                    ForEach(0..<columns, id: \.self) { column in
                        let i = row * columns + column
                        if i < keys.count {
                            let key = keys[i]
                            let selected = previous?.key == key && previous?.modifier == modifier
                            keyTile(id + "key\(key)", DeckPointerShortcut(key: key).title, selected: selected) {
                                preferences.update { $0.map.bind(gesture, to: .init(key: key, modifier: modifier)) }
                                editing = nil
                            }
                        } else { Color.clear.frame(maxWidth: .infinity, minHeight: 44) }
                    }
                }
            }
        }
    }

    private func keyTile(_ id: String, _ title: String, selected: Bool,
                         _ activate: @escaping () -> Void) -> some View {
        button(id, activate) {
            Text(title).frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? DeckInk.onAccent : DeckInk.shell)
                .background(selected ? DeckInk.active : DeckInk.base, in: RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func option(_ action: DeckPointerAction, for gesture: DeckPointerGesture) -> some View {
        let selected = map[gesture] == action
        return button(gesture.rawValue + "." + action.rawValue, {
            preferences.update { $0.map[gesture] = action }
            editing = nil
        }) {
            Text(action.title).multilineTextAlignment(.center).padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? DeckInk.onAccent : DeckInk.shell)
                .background(selected ? DeckInk.active : DeckInk.base, in: RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func button<Content: View>(_ id: String, _ action: @escaping () -> Void, revealPractice: Bool = false,
                                       @ViewBuilder _ content: () -> Content) -> some View {
        let control = Button {
            action()
            if revealPractice { reveal &+= 1 }
        } label: {
            content().font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityIdentifier("session.pointer." + id)
        #if IDECK_MAC_LAB
        return control
        #else
        return control.bcdTouchFocus(prefix, "pointer." + id, radius: 10, action: action)
        #endif
    }

    private func setting(_ title: String, _ id: String, _ value: Bool,
                         _ toggle: @escaping (inout DeckPointerProfile) -> Void) -> some View {
        let action = { preferences.update(toggle) }
        let content = Toggle(title, isOn: Binding(get: { value }, set: { if $0 != value { action() } }))
            .font(.subheadline.weight(.medium)).tint(DeckInk.active)
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            .accessibilityIdentifier("session.pointer." + id)
        #if IDECK_MAC_LAB
        return content
        #else
        return content.bcdTouchFocus(prefix, "pointer." + id, radius: 10, action: action)
        #endif
    }

    private func slider(_ title: String, _ id: String, _ key: WritableKeyPath<DeckPointerMap, Int>,
                        _ range: ClosedRange<Int>, _ step: Int) -> some View {
        let number = map[keyPath: key]
        let formatted = key == \.holdMS ? deckText("\(number) 毫秒", "\(number) ms") : deckText("\(number) 点", "\(number) pt")
        let set: (Int) -> Void = { amount in
            preferences.update { $0.map[keyPath: key] = min(range.upperBound, max(range.lowerBound, amount)) }
        }
        let content = VStack(spacing: 0) {
            HStack {
                Text(title)
                Spacer()
                Text(formatted).monospacedDigit().foregroundStyle(DeckInk.active)
            }
            .font(.subheadline.weight(.medium))
            Slider(value: Binding(get: { Double(map[keyPath: key]) }, set: { set(Int($0.rounded())) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step))
                .tint(DeckInk.active).frame(minHeight: 44)
                .accessibilityLabel(title).accessibilityValue(formatted)
                .accessibilityIdentifier("session.pointer." + id)
        }
        #if IDECK_MAC_LAB
        return content
        #else
        return content.bcdTouchStepper(prefix, "pointer." + id, value: Double(number)) { set(number + $0 * step) }
        #endif
    }
}

/// This local sink never calls either guest bridge. Distinguish selection
/// boxes from drags that move an item or pan a map.
private struct DeckPointerTrial: View {
    let style: DeckPointerStyle
    let map: DeckPointerMap
    @State private var pressed: [Int32] = []
    @State private var message = ""
    @State private var origin: CGPoint?
    @State private var cursor: CGPoint?
    @State private var button: UInt32?
    @State private var boxSelection = false
    @State private var modifier = DeckPointerShortcut.Modifier.none

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(DeckInk.base)
            if let origin, let cursor, origin != cursor {
                if boxSelection {
                    Rectangle()
                        .fill(DeckInk.active.opacity(0.14))
                        .overlay(Rectangle().stroke(DeckInk.active, style: StrokeStyle(lineWidth: 1, dash: [4, 2])))
                        .frame(width: abs(cursor.x - origin.x), height: abs(cursor.y - origin.y))
                        .position(x: (origin.x + cursor.x) / 2, y: (origin.y + cursor.y) / 2)
                } else {
                    Path { path in
                        path.move(to: origin)
                        path.addLine(to: cursor)
                    }
                    .stroke(DeckInk.active.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    Circle().fill(DeckInk.active).frame(width: 7, height: 7).position(origin)
                }
            }
            if let cursor {
                Circle().stroke(DeckInk.active, lineWidth: 2).frame(width: 18, height: 18).position(cursor)
            }
            VStack(spacing: 5) {
                Label(style.title, systemImage: style.symbol)
                    .font(.caption.weight(.semibold)).foregroundStyle(DeckInk.shell)
                Text(message.isEmpty ? deckText("在这里试手势", "Try Gestures Here") : message)
                    .font(.subheadline.bold()).foregroundStyle(DeckInk.active)
                Text(deckText("不会控制游戏", "No input is sent to the game")).font(.caption).foregroundStyle(DeckInk.muted)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .background(DeckInk.base.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
        }
        .frame(minHeight: 112).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay {
            TrialSurface(map: map, send: receive, start: clear, finish: {
                if message.isEmpty { message = DeckPointerAction.off.title }
            })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("session.pointer.trial")
        .accessibilityLabel(style.title + " · " + deckText("手势试用区", "Gesture Practice Area"))
        .accessibilityValue(message)
        .accessibilityHint(deckText("在这里试手势，不会控制游戏。", "Try gestures here without sending input to the game."))
        .onChange(of: map) { _, _ in clear() }
        .onChange(of: pressed) { previous, active in
            // A diagonal can turn into a single direction without another
            // key down. Keep the last complete direction when both lift.
            if previous.count > 1, active.count == 1, let code = active.first {
                message = DeckPointerShortcut(key: code).title
            }
        }
    }

    private func clear() {
        message = ""
        pressed.removeAll(keepingCapacity: true)
        button = nil
        boxSelection = false
        modifier = .none
        origin = nil
        cursor = nil
    }

    private func receive(_ event: DeckPointerEvent) {
        switch event {
        case let .point(p):
            cursor = p
            if button == nil { origin = nil; message = DeckPointerAction.hover.title }
        case let .button(b, down, p):
            if down {
                button = b
                boxSelection = b == 0 && (style == .rts || map.sameActions(as: .preset(.rts)) || modifier == .shift)
                origin = p
                cursor = p
                if modifier == .shift {
                    message = (b == 0 ? DeckPointerAction.shiftLeft : .shiftRight).title
                } else {
                    message = (b == 0 ? DeckPointerAction.left : b == 1 ? .right : .middle).title
                }
            } else {
                button = nil
            }
        case let .wheel(n, _):
            origin = nil
            cursor = nil
            message = (n > 0 ? DeckPointerAction.wheelUp : .wheelDown).title
        case let .key(code, down):
            if let key = DeckPointerShortcut.Modifier(rawValue: code) {
                modifier = down ? key : .none
                if down { message = key.title }
                return
            }
            if !down {
                pressed.removeAll { $0 == code }
                return
            }
            origin = nil
            cursor = nil
            if DeckPointerShortcut.supported.contains(code) {
                pressed.append(code)
                message = pressed.map { DeckPointerShortcut(key: $0, modifier: modifier).title }.joined(separator: " + ")
            } else {
                message = DeckPointerGesture.hold.choices.first { $0.key == code }?.title ?? ""
            }
        }
    }

    private struct TrialSurface: UIViewRepresentable {
        let map: DeckPointerMap
        let send: (DeckPointerEvent) -> Void
        let start: () -> Void
        let finish: () -> Void
        func makeUIView(context: Context) -> PracticeView { PracticeView() }
        func updateUIView(_ view: PracticeView, context: Context) {
            if view.map != map { view.input.cancel(deliver: false); view.map = map }
            view.send = send
            view.start = start
            view.finish = finish
        }
        static func dismantleUIView(_ view: PracticeView, coordinator: ()) { view.input.cancel(deliver: false) }
    }

    private final class PracticeView: UIView {
        let input = DeckPointerInput(game: false)
        var map = DeckPointerMap.preset(.standard)
        var send: (DeckPointerEvent) -> Void = { _ in }
        var start: () -> Void = {}
        var finish: () -> Void = {}
        private let pan = UIPanGestureRecognizer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = true
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            addGestureRecognizer(pan)
        }
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { input.cancel(deliver: false); return }
            var parent = superview
            while let view = parent {
                if let list = view as? UIScrollView { list.panGestureRecognizer.require(toFail: pan) }
                parent = view.superview
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if !input.active { start() }
            input.receive(touches, phase: .began, in: self, map: map, send: send)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            input.receive(touches, phase: .moved, in: self, map: map, send: send)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            input.receive(touches, phase: .ended, in: self, map: map, send: send)
            if !input.active { finish() }
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { input.cancel() }
    }
}
