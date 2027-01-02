// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Editing is modal. Only the editor uses a solid backing.
private struct DeckEditorSurface: View {
    var body: some View {
        let shell = RoundedRectangle(cornerRadius: 20, style: .continuous)
        shell.fill(LinearGradient(colors: [DeckInk.inset, DeckInk.base],
                                  startPoint: .top, endPoint: .bottom))
            .opacity(0.94)
            .overlay(shell.strokeBorder(Color.white.opacity(0.21), lineWidth: 1))
            .shadow(color: .black.opacity(0.32), radius: 7, y: 3)
            .allowsHitTesting(false)
    }
}

private struct DeckToolButton: View {
    let id: String
    let symbol: String
    let name: String
    var label = true
    var selected = false
    var primary = false
    var enabled = true
    var width: CGFloat = 84
    let perform: () -> Void

    var body: some View {
        Button {
            BCDTouchHaptic.tap()
            perform()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: label ? 16 : 18, weight: .semibold))
                    .frame(width: 22)
                if label {
                    Text(verbatim: name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
            }
            .foregroundStyle(primary ? DeckInk.onAccent : selected ? DeckInk.active : DeckInk.shell)
            .frame(width: width, height: DeckPlayLayout.button)
            .background(primary ? DeckInk.active : selected ? DeckInk.active.opacity(0.14) : .clear,
                        in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.42)
        .accessibilityIdentifier("session." + id)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension DeckPlayLayout {
    static func controls(_ items: [BCDTouchItem], scale: Double, area: CGRect) -> [CGRect] {
        items.map { item in
            let d = BCDTouchGeometry.diameter(scale: item.scale, layoutScale: scale)
            let shape = BCDTouchGeometry.size(item.shape, diameter: d)
            // Pad surfaces follow the outline. A nominal circle would
            // double the height of View/Menu and unnecessarily move the HUD.
            let circle: CGFloat = item.action.isPad ? 0 : d
            let width = max(shape.width, circle), height = max(shape.height, circle)
            return CGRect(x: area.minX + item.x * area.width - width / 2,
                          y: area.minY + item.y * area.height - height / 2,
                          width: width, height: height)
        }
    }
}

extension DeckPlayBar {
    /// Both hosts supply the visible controller's regions. The sidebar can
    /// still report its old frame for one update while it disappears.
    func avoidingTouchControls(_ pointer: DeckPointerPreferences) -> Self {
        var bar = self
        if !visible { bar.obstacles = pointer.sidebarObstacles }
        bar.turnOrder = pointer.turnOrder(in: viewport)
        return bar
    }
}

struct DeckPlayBar: View {
    let viewport: CGSize
    let insets: EdgeInsets
    let visible: Bool
    let showsLayouts: Bool
    var menuSendsEscape = false
    var minimumDragDistance: CGFloat = 8
    var keepPadTarget = false
    var quickSwitch = false
    var escape: (() -> Void)?
    var obstacles: [CGRect] = []
    var turnOrder: CGRect?
    let report: (CGRect) -> Void
    let keyboard: () -> Void
    let toggleVisible: () -> Void
    let layouts: () -> Void
    let edit: () -> Void
    let menu: () -> Void
    var help: (() -> Void)? = nil
    var highlightHelp = false
    var noticeOnly = false

    @AppStorage("bcdMenuButtonX") private var nx = 0.5
    @AppStorage("bcdMenuButtonY") private var ny = 0.0
    @AppStorage("iDeck.playBar.folded") private var folded = true
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @GestureState private var drag = CGSize.zero
    @GestureState private var touching = false
    @State private var hovering = false
    @State private var dimmed = false
    @State private var activity = 0
    @State private var padAnchor: CGPoint?

    // The session only uses a reported frame in the viewport it came from.
    private struct FrameReport: Equatable {
        let frame: CGRect
        let viewport: CGSize
    }

    private func placement(_ anchor: CGPoint, shift: CGSize = .zero) -> DeckPlayLayout {
        let safe = CGRect(x: insets.leading, y: insets.top,
                          width: max(0, viewport.width - insets.leading - insets.trailing),
                          height: max(0, viewport.height - insets.top - insets.bottom))
        return DeckPlayLayout(viewport: viewport, safe: safe, anchor: anchor,
                              shift: shift, collapsed: folded, layouts: showsLayouts, help: help != nil,
                              highlightHelp: highlightHelp, quickSwitch: quickSwitch, escape: escape != nil,
                              noticeOnly: noticeOnly, avoiding: obstacles, turnOrder: turnOrder)
    }

    var body: some View {
        let base = placement(padAnchor ?? CGPoint(x: nx, y: ny))
        let view = drag == .zero ? base : placement(base.moved(by: .zero, in: viewport), shift: drag)
        let stayBright = reduceTransparency || contrast == .increased || voiceOver || switchControl
            || touching || hovering || drag != .zero
        let restingOpacity = dimmed ? 0.15 : (folded ? 0.60 : 0.82)
        HStack(spacing: 0) {
            ForEach(view.tools, id: \.rawValue) { tool in
                button(tool, in: base)
            }
        }
        // Keep each icon independently reachable when the game menu closes.
        .accessibilityElement(children: .contain)
        .opacity(stayBright ? 1 : restingOpacity)
        .animation(dimmed && !reduceMotion ? .easeOut(duration: 0.35) : nil, value: dimmed)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: highlightHelp) { activity &+= 1 }
        .task(id: stayBright ? nil : activity) {
            dimmed = false
            guard !stayBright else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            dimmed = true
        }
        .highPriorityGesture(DragGesture(minimumDistance: minimumDragDistance, coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                state = value.translation
            }
            .onEnded { value in
                let placed = placement(base.moved(by: .zero, in: viewport), shift: value.translation)
                let end = placed.moved(by: .zero, in: viewport)
                padAnchor = nil
                nx = end.x
                ny = end.y
            })
        // Observe contact after the move gesture so a press wakes the bar without stealing drags.
        .simultaneousGesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($touching) { _, pressed, _ in pressed = true })
        .position(x: view.frame.midX, y: view.frame.midY)
        .onChange(of: FrameReport(frame: view.frame, viewport: viewport), initial: true) { _, value in
            report(value.frame)
        }
        .onChange(of: viewport) { padAnchor = nil }
        .onChange(of: insets) { padAnchor = nil }
        .onChange(of: view.tools) { padAnchor = nil }
        .onDisappear { report(.zero) }
    }

    // Keep short Voice Control commands available without drawing captions over the game.
    private func voiceAlias(_ tool: DeckPlayLayout.Tool) -> String? {
        switch tool {
        case .fold: folded ? deckText("展开", "More") : deckText("收起", "Fold")
        case .menu: menuSendsEscape ? "Esc" : deckText("菜单", "Menu")
        case .keyboard: nil
        case .pad: quickSwitch && visible ? deckText("触控", "Touch") : deckText("手柄", "Pad")
        case .layouts: deckText("布局", "Layout")
        case .edit: deckText("编辑", "Edit")
        case .help: noticeOnly ? nil : deckText("帮助", "Help")
        case .escape: "Esc"
        }
    }

    private func hint(_ tool: DeckPlayLayout.Tool) -> String {
        if tool == .menu && !menuSendsEscape {
            return deckText("打开游戏菜单，调整显示与操控或查看工具。", "Open the game menu for display settings, controls and tools.")
        }
        return tool == .fold ? deckText("也可以拖动悬浮栏，调整它在屏幕上的位置。", "Drag the floating bar to reposition it.") : ""
    }

    /// The shadow hugs the symbol so bright and dark games can both show through.
    private func button(_ tool: DeckPlayLayout.Tool, in layout: DeckPlayLayout) -> some View {
        let item: (symbol: String, title: String, action: () -> Void)
        switch tool {
        case .fold:
            item = (folded ? "chevron.left.2" : "chevron.right.2",
                    folded ? deckText("展开悬浮栏", "Expand Floating Bar") : deckText("收起悬浮栏", "Collapse Floating Bar"), { folded.toggle() })
        case .keyboard: item = ("keyboard", deckText("键盘", "Keyboard"), keyboard)
        case .pad:
            if quickSwitch {
                item = (visible ? "hand.tap" : "gamecontroller",
                        visible ? deckText("切到触控", "Switch to Touch") : deckText("切回虚拟手柄", "Switch to Controller"), toggleVisible)
            } else {
                item = (visible ? "gamecontroller.fill" : "gamecontroller",
                        visible ? deckText("隐藏虚拟手柄", "Hide Virtual Controller") : deckText("显示虚拟手柄", "Show Virtual Controller"), toggleVisible)
            }
        case .layouts: item = ("square.grid.2x2", deckText("选择布局", "Choose Layout"), layouts)
        case .edit: item = ("slider.horizontal.3", deckText("编辑虚拟手柄", "Edit Virtual Controller"), edit)
        case .help:
            item = (highlightHelp ? "info.circle.fill" : "info.circle",
                    highlightHelp ? deckText("Steam 服务提示和运行帮助", "Steam Services & Help") : deckText("Mac 游戏运行帮助", "Mac Game Help"), { help?() })
        case .escape: item = ("escape", deckText("发送 Esc 键", "Send Esc"), { escape?() })
        case .menu: item = ("line.3.horizontal", menuSendsEscape ? deckText("发送 Esc 键", "Send Esc") : deckText("游戏菜单", "Game Menu"), menu)
        }
        let short = voiceAlias(tool) ?? item.title
        return Button {
            activity &+= 1
            BCDTouchHaptic.tap()
            // Hiding a pad removes its obstacles. Keep the switch under the
            // finger without rewriting the saved anchor or reserving the pad.
            if keepPadTarget && tool == .pad {
                padAnchor = visible ? layout.moved(by: .zero, in: viewport) : nil
            }
            item.action()
        } label: {
            Group {
                if tool == .escape || (tool == .menu && menuSendsEscape) {
                    Text(verbatim: "Esc").font(.system(size: 14, weight: .semibold))
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: tool == .fold ? 13 : 16, weight: .semibold))
                }
            }
            .foregroundStyle(tool == .help && highlightHelp ? DeckInk.active : DeckInk.shell)
            .shadow(color: .black.opacity(0.98), radius: 1.3, y: 0.5)
            .frame(width: DeckPlayLayout.button, height: DeckPlayLayout.button)
            .contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .accessibilityIdentifier("session.bar." + tool.rawValue)
        .accessibilityLabel(Text(verbatim: item.title))
        .accessibilityInputLabels(short == item.title
            ? [Text(verbatim: item.title)]
            : [Text(verbatim: item.title), Text(verbatim: short)])
        .accessibilityHint(Text(verbatim: hint(tool)))
    }
}

/// Editing owns the entire overlay, including the area outside the toolbar.
/// Preserve the existing per-control inspector, preset picker and edit baseline.
struct DeckEditBar: View {
    let available: CGFloat
    let hasLayouts: Bool
    let showingLayouts: Bool
    let changed: Bool
    let add: () -> Void
    let layouts: () -> Void
    let revert: () -> Void
    let done: () -> Void

    var body: some View {
        let width = min(89, max(44, floor((available - 16) / (hasLayouts ? 4 : 3))))
        HStack(spacing: 0) {
            DeckToolButton(id: "edit.add", symbol: "plus", name: deckText("添加", "Add"), label: width >= 68,
                           width: width, perform: add)
            if hasLayouts {
                DeckToolButton(id: "edit.layouts", symbol: "square.grid.2x2", name: deckText("布局", "Layout"),
                               label: width >= 68, selected: showingLayouts, width: width, perform: layouts)
            }
            DeckToolButton(id: "edit.revert", symbol: "arrow.uturn.backward", name: deckText("还原", "Revert"),
                           label: width >= 68, enabled: changed, width: width, perform: revert)
                .accessibilityHint(deckText("放弃本轮编辑的改动", "Discard changes from this edit"))
            DeckToolButton(id: "edit.done", symbol: "checkmark", name: deckText("完成", "Done"), label: width >= 68,
                           primary: true, width: width, perform: done)
                .accessibilityLabel(deckText("完成编辑", "Finish Editing"))
        }
        .padding(4)
        .background(DeckEditorSurface())
    }
}

#if !IDECK_MAC_LAB
struct DeckPadToggle: View {
    let visible: Bool
    let prefix: String?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                Label(deckText("虚拟手柄", "Virtual Controller"), systemImage: "gamecontroller.fill").font(.headline)
                Spacer()
                DeckGameSwitch(on: visible)
            }
            .foregroundStyle(.white).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(DeckPress())
        .bcdTouchFocus(prefix, "visible", radius: 10, action: toggle)
        .accessibilityValue(visible ? deckText("已显示", "Visible") : deckText("已隐藏", "Hidden"))
        .accessibilityIdentifier("session.pad.visible")
    }
}
#endif
