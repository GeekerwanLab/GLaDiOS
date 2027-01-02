// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import SwiftUI
import UIKit

private typealias Tool = DeckCRPGLayout.Tool

private enum PanelChange {
    case page(DeckCRPGLayout.Page)
    case move(CGSize)
    case dock(CGSize)
}

private extension DeckCRPGLayout.Tool {
    var label: (String, String) {
        switch self {
        case .highlight: ("eye", deckText("高亮", "Reveal"))
        case .confirm: ("scope", deckText("确认", "Confirm"))
        case .cancel: ("arrow.uturn.backward", deckText("取消", "Cancel"))
        case .more: ("ellipsis", deckText("更多", "More"))
        case .sight: ("eye.slash", deckText("视野", "Sight"))
        case .center: ("location.viewfinder", deckText("归位", "Center"))
        case .jump: ("arrow.up.forward", deckText("跳跃", "Jump"))
        case .tactical: ("square.3.layers.3d.top.filled", deckText("俯视", "Top view"))
        case .party: ("person.2", deckText("队伍", "Party"))
        case .map: ("map", deckText("地图", "Map"))
        case .turn: ("hourglass", deckText("长按空格", "Hold Space"))
        case .fold: ("minus", deckText("收起", "Hide"))
        case .unfold: ("plus", deckText("辅助键", "Tools"))
        }
    }

    var hint: String {
        switch self {
        case .highlight: deckText("按住显示物品标签，另一指可点选。", "Hold to show item labels. Tap one with another finger.")
        case .confirm: deckText("轻点在光标处按左键。拖动可微调光标，松手不会点击。", "Tap to left-click at the pointer. Drag for fine aim and lift without clicking.")
        case .cancel: deckText("轻点发送 Esc 取消瞄准或返回。长按后松开，在光标处按右键。", "Tap for Esc to cancel aim or go back. Hold and release to right-click at the pointer.")
        case .sight: deckText("按住 Shift 查看敌人视野。", "Hold Shift to show enemy sight lines.")
        case .center: deckText("按 Home 回到当前角色。", "Press Home to center on the active character.")
        case .jump: deckText("按 Z 选择跳跃落点。", "Press Z to aim a jump.")
        case .tactical: deckText("按 O 切换战术视角。", "Press O to toggle tactical view.")
        case .party: deckText("轻点查看队伍，长按打开当前角色的背包。辅助键会收回一列，点「取消」返回。",
                              "Tap for the party or hold for the selected character’s inventory. Shortcuts return to one column. Tap Cancel to go back.")
        case .map: deckText("按 M 打开地图，辅助键会收回一列。点「取消」返回。",
                            "Press M to open the map. Shortcuts return to one column. Tap Cancel to go back.")
        case .turn: deckText("长按后松开发送空格，跳过对白或结束回合。", "Hold and release for Space to skip dialogue or end a turn.")
        case .more: deckText("轻点切换页面，长按收起。拖动可移动辅助键。", "Tap to switch pages, hold to hide, or drag to move the shortcuts.")
        case .unfold: deckText("轻点展开，拖动可移动辅助键。", "Tap to show shortcuts or drag to reposition them.")
        case .fold: deckText("只显示加号，轻点即可展开。", "Show only the plus button. Tap it to reopen.")
        }
    }

    var holdAction: (String, String)? {
        switch self {
        case .cancel: ("cursorarrow.click", deckText("右键", "Right-click"))
        case .party: ("bag", deckText("背包", "Bag"))
        case .more: Tool.fold.label
        default: nil
        }
    }

    var showsHold: Bool { self == .turn || holdAction != nil }

    func event(down: Bool, longPress: Bool = false) -> BCDTouchEvent? {
        switch self {
        case .highlight: .key(0x12, down: down)
        case .confirm: .mouse(down ? BCDTouchEvent.leftDown : BCDTouchEvent.leftUp)
        // At a turn portrait, right-click opens the actor menu and leaves
        // the selected spell armed. Esc cancels it regardless of the target.
        case .cancel: longPress ? .mouse(down ? BCDTouchEvent.rightDown : BCDTouchEvent.rightUp)
                                : .key(0x1B, down: down)
        case .sight: .key(0x10, down: down)
        case .center: .key(0x24, down: down)
        case .jump: .key(0x5A, down: down)
        case .tactical: .key(0x4F, down: down)
        case .party: .key(longPress ? 0x49 : 0x09, down: down)
        case .map: .key(0x4D, down: down)
        case .turn: .key(0x20, down: down)
        case .more, .fold, .unfold: nil
        }
    }
}

/// No absolute cursor moves originate in this view. Slide on the picture to
/// preview a spell or a path, lift, then confirm at the undisturbed cursor.
struct DeckCRPGControls: View {
    @ObservedObject var preferences: DeckPointerPreferences
    let bounds: CGRect
    let insets: EdgeInsets
    var generation: () -> Int = { 0 }
    let nudge: (CGPoint) -> Void
    let send: (BCDTouchEvent) -> Void
    @State private var page = DeckCRPGLayout.Page.basic
    @State private var drag = CGSize.zero

    var body: some View {
        let safe = bounds.inset(by: UIEdgeInsets(top: insets.top, left: insets.leading,
                                                 bottom: insets.bottom, right: insets.trailing))
        let map = preferences.profile.map
        if let side = map.sidebar,
           let layout = DeckCRPGLayout(in: safe, side: side, page: page, position: map.sidebarPosition, drag: drag) {
            HStack(alignment: .bottom, spacing: layout.gap) {
                ForEach(layout.columns, id: \.self) { column in
                    VStack(spacing: layout.gap) {
                        ForEach(column, id: \.self) { tool in
                            DeckCRPGKey(tool: tool, expanded: page == .expanded, generation: generation,
                                        nudge: nudge, send: send) { action in
                                switch action {
                                case .page(let next): page = next
                                case .move(let translation): drag = translation
                                case .dock(let translation):
                                    drag = .zero
                                    guard let target = DeckCRPGLayout(in: safe, side: side, page: page,
                                        position: map.sidebarPosition, drag: translation) else { return }
                                    preferences.update {
                                        $0.map.sidebar = target.dock
                                        $0.map.sidebarPosition = target.position
                                    }
                                }
                            }
                            .frame(width: layout.key.width, height: layout.key.height)
                        }
                    }
                }
            }
            .position(x: layout.frame.midX, y: layout.frame.midY)
            .onChange(of: layout.hitRegions, initial: true) { _, regions in preferences.sidebarObstacles = regions }
            .onDisappear { preferences.sidebarObstacles = []; drag = .zero }
            .transaction { $0.animation = nil }
        }
    }
}

private struct DeckCRPGKey: View {
    let tool: Tool
    let expanded: Bool
    let generation: () -> Int
    let nudge: (CGPoint) -> Void
    let send: (BCDTouchEvent) -> Void
    let change: (PanelChange) -> Void
    private static let holdDuration: TimeInterval = 0.45
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Phase { case idle, pressed, armed, adjusting }
    @State private var phase = Phase.idle

    private var label: (String, String) {
        phase == .adjusting
            ? ("arrow.up.and.down.and.arrow.left.and.right", deckText("微调", "Adjust"))
            : tool == .more && expanded ? ("xmark", deckText("返回", "Less")) : tool.label
    }

    var body: some View {
        let (symbol, title) = phase == .armed ? tool.holdAction ?? label : label
        let lit = phase == .armed || (phase != .idle && !tool.showsHold)
        let background = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(spacing: tool == .turn ? 0 : 2) {
            Image(systemName: symbol).font(.system(size: tool == .turn ? 15 : 17, weight: .semibold))
                .foregroundStyle(lit ? DeckInk.onAccent : tool == .confirm ? DeckInk.active : DeckInk.shell)
            Text(verbatim: title).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(lit ? DeckInk.onAccent : DeckInk.shell)
                .multilineTextAlignment(.center).lineLimit(tool == .turn ? 2 : 1)
                .minimumScaleFactor(0.8).padding(.horizontal, 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(lit ? DeckInk.active : DeckInk.base.opacity(0.74), in: background)
        .overlay(background.strokeBorder(DeckInk.shell.opacity(0.26), lineWidth: 1))
        .overlay {
            if tool.showsHold && !reduceMotion {
                background.inset(by: 1.5).trim(from: 0, to: phase == .pressed ? 1 : 0)
                    .stroke(DeckInk.active, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .animation(phase == .pressed ? .linear(duration: Self.holdDuration) : nil, value: phase)
                    .opacity(phase == .pressed ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
        .overlay {
            KeySurface(tool: tool, title: title, generation: generation, nudge: nudge, send: send, change: change,
                       update: { phase = $0 }, action: { held in
                switch tool {
                case .more: change(.page(held ? .folded : expanded ? .basic : .expanded))
                case .fold: change(.page(.folded))
                case .unfold: change(.page(.basic))
                default: break
                }
            })
        }
    }

    private struct KeySurface: UIViewRepresentable {
        let tool: Tool
        let title: String
        let generation: () -> Int
        let nudge: (CGPoint) -> Void
        let send: (BCDTouchEvent) -> Void
        let change: (PanelChange) -> Void
        let update: (Phase) -> Void
        let action: (Bool) -> Void

        func makeUIView(context: Context) -> Key { Key() }
        func updateUIView(_ view: Key, context: Context) {
            view.binding = self
            view.accessibilityIdentifier = "session.crpg." + tool.rawValue
            view.accessibilityLabel = title
            view.accessibilityHint = tool.hint
            view.accessibilityCustomActions = tool.holdAction.map { action in
                [UIAccessibilityCustomAction(name: action.1) { [weak view] _ in
                    view?.performAction(longPress: true) ?? false
                }]
            }
        }
        static func dismantleUIView(_ view: Key, coordinator: ()) {
            view.releasePress()
            view.binding = nil
        }
    }

    /// Modifiers last exactly as long as the finger. All other buttons
    /// commit inside on lift and pulse long enough for a polling guest.
    private final class Key: UIControl {
        var binding: KeySurface?
        private var owner: Int?
        private var start: TimeInterval?
        private var timer: Timer?
        private var pendingRelease: BCDTouchEvent?
        private var aim: DeckCRPGAim?
        private var handle: CGPoint?
        private var moving = false

        init() {
            super.init(frame: .zero)
            isAccessibilityElement = true
            accessibilityTraits = .button
            NotificationCenter.default.addObserver(self, selector: #selector(reset),
                name: UIApplication.willResignActiveNotification, object: nil)
        }
        required init?(coder: NSCoder) { nil }

        private func press(longPress: Bool = false) {
            guard pendingRelease == nil, let binding,
                  let event = binding.tool.event(down: true, longPress: longPress) else { return }
            pendingRelease = binding.tool.event(down: false, longPress: longPress)
            binding.send(event)
        }

        @objc func reset() {
            let active = owner != nil
            if moving { binding?.change(.move(.zero)) }
            releasePress()
            if active { binding?.update(.idle) }
        }

        func releasePress() {
            timer?.invalidate()
            timer = nil
            start = nil
            aim = nil
            handle = nil
            moving = false
            let release = pendingRelease
            pendingRelease = nil
            let previous = owner
            owner = nil
            if let binding, previous == binding.generation(), let release { binding.send(release) }
        }

        override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard let binding, touch.type == .direct else { return false }
            reset()
            owner = binding.generation()
            start = touch.timestamp
            binding.update(.pressed)
            if binding.tool.showsHold {
                // Arm the face on the input clock. A busy game may skip the
                // final frame of the progress animation. Only lift commits.
                let due = touch.timestamp + DeckCRPGKey.holdDuration
                schedule(after: max(0, due - ProcessInfo.processInfo.systemUptime)) { key in
                    guard let binding = key.binding, key.owner == binding.generation() else { key.reset(); return }
                    binding.update(.armed)
                }
            }
            if binding.tool == .confirm { aim = DeckCRPGAim(at: touch.location(in: nil)) }
            if binding.tool == .more || binding.tool == .unfold { handle = touch.location(in: nil) }
            if binding.tool == .highlight || binding.tool == .sight { press() }
            return true
        }

        private func translation(_ touch: UITouch) -> CGSize? {
            guard let handle else { return nil }
            let p = touch.location(in: nil)
            let delta = CGSize(width: p.x - handle.x, height: p.y - handle.y)
            guard moving || hypot(delta.width, delta.height) >= 10 else { return nil }
            return delta
        }

        override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
            guard let binding, owner == binding.generation() else { reset(); return false }
            if let delta = translation(touch) {
                if !moving { timer?.invalidate(); binding.update(.idle) }
                moving = true
                binding.change(.move(delta))
                return true
            }
            if aim != nil {
                let active = aim?.adjusting
                if let delta = aim?.move(to: touch.location(in: nil)) { binding.nudge(delta) }
                if active != aim?.adjusting { binding.update(.adjusting) }
                return true
            }
            guard bounds.insetBy(dx: -8, dy: -8).contains(touch.location(in: self)) else { reset(); return false }
            return true
        }

        override func cancelTracking(with event: UIEvent?) { reset() }

        override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
            guard let touch, let start, let binding, owner == binding.generation() else { reset(); return }
            if let delta = translation(touch) {
                moving = false
                reset()
                binding.change(.dock(delta))
                return
            }
            if let delta = aim?.move(to: touch.location(in: nil)) { binding.nudge(delta) }
            let long = touch.timestamp - start >= DeckCRPGKey.holdDuration
            guard aim?.adjusting != true, pendingRelease == nil, bounds.contains(touch.location(in: self)),
                  binding.tool != .turn || long else { reset(); return }
            activate(longPress: long)
        }

        override func accessibilityActivate() -> Bool {
            performAction(longPress: false)
        }

        func performAction(longPress: Bool) -> Bool {
            guard let binding, window != nil else { return false }
            reset()
            owner = binding.generation()
            activate(longPress: longPress)
            return true
        }

        private func activate(longPress: Bool = false) {
            guard let binding else { return }
            start = nil
            guard binding.tool.event(down: true) != nil else { reset(); binding.action(longPress); return }
            let duration = binding.tool == .highlight || binding.tool == .sight ? 1.5 : 0.08
            schedule(after: duration) { key in
                // Release Tab, I or M before making room for the third
                // inventory or the fast travel list. Leave Confirm and Cancel in place.
                let owner = key.owner
                key.reset()
                if let binding = key.binding, owner == binding.generation(),
                   binding.tool == .party || binding.tool == .map {
                    binding.change(.page(.basic))
                }
            }
            press(longPress: longPress)
        }

        private func schedule(after delay: TimeInterval, _ action: @escaping @MainActor (Key) -> Void) {
            timer?.invalidate()
            let next = Timer(timeInterval: delay, repeats: false) { [weak self] tick in
                MainActor.assumeIsolated {
                    guard let self, self.timer === tick else { return }
                    self.timer = nil
                    action(self)
                }
            }
            timer = next
            RunLoop.main.add(next, forMode: .common)
        }
    }
}
