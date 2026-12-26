# SPDX-License-Identifier: GPL-3.0-only
"""Shared controller surface, per-title calibration and finger ownership."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def pad_state(code):
    # Keep the pinned XInput samples, arbitration and notices. The Windows
    # and Mac builds both compile DeckPadSurface.swift as their UIKit layer.
    end = "// MARK: - UIKit touch lifetime"
    if (code.count(end) != 1 or code.count("struct TouchGamepadState {") != 1
            or code.count("struct TouchPadSurface: UIViewRepresentable {") != 1):
        raise ValueError("Unexpected touch gamepad input boundary")
    return code[:code.index(end)] + """
// A finger may still own a centered stick or a stationary swipe.
extension TouchGamepadState {
    var hasActiveTouches: Bool { !holds.isEmpty }
}
// UIKit delivery: App/Integration/DeckPadSurface.swift
"""


def layer(code):
    # The nonisolated == needs Sendable references for identity comparisons.
    for name in ("BCDTouchInput", "BCDTouchArranging"):
        declaration = f"@MainActor protocol {name}: AnyObject"
        if code.count(declaration) != 1 or declaration + " {" not in code:
            raise ValueError(f"Unexpected {name} declaration")
        code = code.replace(declaration, declaration + ", Sendable")

    # Extension-only overloads on a protocol existential call the fallbacks
    # even for a live input adapter, silently losing follow and hold settings.
    before = "    func send(_ event: BCDTouchEvent)\n"
    body = "    var body: some View {\n        ZStack(alignment: .topLeading) {\n            if editing, let arranging {"
    if code.count(before) != 1 or code.count(body) != 1:
        raise ValueError("Unexpected touch layer interface")
    code = code.replace(before, before + """    func padSurface(control: UUID, name: String, latches: Bool, changed: @escaping (CGSize, Bool) -> Void) -> AnyView
    func floatingPadSurface(control: UUID, name: String, diameter: CGFloat, follow: Bool,
                            changed: @escaping (CGSize, Bool) -> Void, landed: @escaping (CGSize?) -> Void) -> AnyView
""")
    return code.replace(body, """    @ObservedObject private var deckSticks = DeckStickPreferences.shared

    var body: some View {
        let items = DeckPadAreas.presented(self.items, size: screen, swipe: !editing && deckSticks.value.mode == .swipe)
        ZStack(alignment: .topLeading) {
            if editing, arranging != nil {""")


def integrate(read, files, replace, section):
    files["TouchGamepad"] = pad_state(read("TouchGamepad"))
    files["BCDTouchControls"] = layer(read("BCDTouchControls"))
    replace("BCDSessionFeelLive", "        self.entry = entry\n        orientationAtStart =",
            '''        self.entry = entry
        DeckStickPreferences.shared.select("win." + (entry.steamAppID.map(String.init) ?? entry.id.uuidString))
        orientationAtStart =''')
    replace("BCDTouchLayouts", "    var visible = true\n    var layouts = BCDTouchLayouts()",
            "    var visible = true\n    var rightStickDiameter: CGFloat? = 96\n    var layouts = BCDTouchLayouts()")
    replace("BCDTouchLive", "BCDTouchMenuState(visible: model.visible, layouts: layouts,",
            '''BCDTouchMenuState(visible: model.visible,
                          rightStickDiameter: model.controls.first { $0.action.padName == "RS" }.map(TouchControlsModel.diameter),
                          layouts: layouts,''')
    replace("BCDTouchLayouts", '                BCDTouchSliderRow(title: "Opacity", value: state.opacity,',
            '''                if let d = state.rightStickDiameter { DeckStickDisclosure(prefix: focusPrefix, diameter: d) }
                BCDTouchSliderRow(title: "Opacity", value: state.opacity,''')
    content = "ContentView"
    # Resolve the layout directly, not from whether the controller happens
    # to be suspended for a menu, auto-hide, rotation or an editor transition.
    section(content, "/// Touches on the game view outside the on-screen controls",
            "@MainActor enum TouchMouseGate {",
            "/// Explicit pointer choices apply outside the virtual controller layout.\n")
    section(content, "    /// Set by TouchControlsOverlay.configureGamepad:", "/// iPhone Duo's tabletop pose",
            '''    static var padOverlay: Bool {
        let library = LibraryModel.shared
        guard library.current != nil, !library.desktopHome else { return false }
        let model = TouchControlsModel.shared
        return model.visible && model.controls.contains { $0.action.padName.map(TouchPadAction.supported) ?? false }
    }

    static var override: Mode?
    static func refresh() { MetalBackedView.keyboardTarget?.deckUpdatePadLock(padOverlay) }
}

''')
    replace(content, "        TouchMouseGate.padOverlay = accepting && !ids.isEmpty", "        TouchMouseGate.refresh()")
    replace(content, "GamepadInput.shared.configureTouch(controls: []); TouchMouseGate.padOverlay = false",
            "GamepadInput.shared.configureTouch(controls: []); MetalBackedView.keyboardTarget?.deckUpdatePadLock(true)")
    replace(content, "        guard let w = window else { return }   // detach: leave the host be",
            """        guard let w = window else { deckUpdatePadLock(true); return }
        deckUpdatePadLock(TouchMouseGate.padOverlay)""")
    replace("BCDTouchLive", 'reason: "touch-on")\n        }', 'reason: "touch-on")\n        }\n        TouchMouseGate.refresh()')
    # Preserve the explicit "Never" outside the virtual pad, including custom
    # gestures which intentionally precede the original pointer-only filter.
    replace(content, "guard TouchMouseGate.suppressing(touchpad: touchPointerMode, desktop: desktopMode) else { return touches }",
            "guard (TouchMouseGate.override ?? TouchMouseGate.mode) == .off else { return touches }")
    replace(content, """        let all = padGesture ? (event?.touches(for: self) ?? []) : (event?.allTouches ?? [])
        return all.filter { $0.phase != .ended && $0.phase != .cancelled }""",
            """        let all = event?.touches(for: self) ?? []
        return all.filter {
            $0.phase != .ended && $0.phase != .cancelled &&
                deckContacts.accepted.contains(ObjectIdentifier($0)) && !tmgSwallowed.contains(ObjectIdentifier($0))
        }""")
    for stage in ("began", "moved", "ended", "cancelled"):
        marker = f"        guard let touches = BCDTouchExtras.filter(self, touches, .{stage})"
        replace(content, marker, f"        guard let touches = deckFilter(touches, .{stage}) else {{ return }}\n" + marker)
    # Capture the last actual contact position so the transition can release
    # a direct Windows drag without inventing a move or a new click.
    code = read(content)
    for stage in ("down", "move", "up"):
        original = "winios_post_touch_" + stage + "(x, y)"
        if original not in code:
            raise ValueError("Missing direct input hook: " + stage)
        code = code.replace(original, "deckTouch" + stage.title() + "(x, y)")
    files[content] = code
    anchor = "    // Direct touches that began while TouchMouseGate"
    replace(content, anchor, (ROOT / "Runtime/Input/DeckTouchGate.swift.inc").read_text() + "\n" + anchor)
    for timer in ("self.tmGeneration == gen", "self.touchGeneration == gen"):
        replace(content, timer, timer + ", !TouchMouseGate.padOverlay")
    # Match the effective swipe area to the control layer, including a custom
    # offset and a separate controls region on folding screens.
    replace(content, "    func hitsInteractive(_ p: CGPoint,", "    @MainActor func hitsInteractive(_ p: CGPoint,")
    # Triggers and shoulders are wider than their base diameter; the
    # window must not drop touches on the visible ends of those buttons.
    replace(content, "            if hypot(p.x - cx, p.y - cy) <= r { return true }",
            """            if let name = c.action.padName {
                if BCDTouchGeometry.inside(CGPoint(x: p.x - cx, y: p.y - cy), BCDTouchAction.pad(name).shape,
                                           diameter: Double(r * 2)) { return true }
            } else if hypot(p.x - cx, p.y - cy) <= r { return true }""")
    anchor = "        let area = editing ? bounds : (controlsArea ?? bounds)\n"
    replace(content, anchor, anchor + '''        if !editing, DeckStickPreferences.shared.value.mode == .swipe,
           let stick = controls.first(where: { $0.action.padName == "RS" }), stick.zone == nil {
            let zone = DeckPadAreas.swipeZone(x: stick.nx, y: stick.ny, in: area.size)
            if DeckPadAreas.contains(CGPoint(x: p.x - area.minX, y: p.y - area.minY),
                                     center: CGPoint(x: stick.nx * area.width, y: stick.ny * area.height),
                                     zone: zone, size: area.size) { return true }
        }
''')
    extras = "BCDTouchExtrasLive"
    replace(extras, "    static let aim = BCDAimLive()", """    static func cancelForPad() {
        guard active else { return }
        aim.cancelForPad()
        gestures.cancelForPad()
        pencil.cancelForPad()
    }

    static let aim = BCDAimLive()""")
    replace(extras, "    private var touch = BCDAimTouch()", """    private var touch = BCDAimTouch()
    func cancelForPad() { touch.reset(); stickRest() }""")
    replace(extras, "    private var tracker = BCDGestureTracker()", """    private var tracker = BCDGestureTracker()
    func cancelForPad() { tracker.cancel() }""")
    replace(extras, "    private var pointer = BCDPencilPointer()", """    private var pointer = BCDPencilPointer()
    func cancelForPad() { post(pointer.reset()) }""")
    replace(extras, "guard settings.isOn, let view = installedOn, recognizer.state",
            "guard !TouchMouseGate.padOverlay, settings.isOn, let view = installedOn, recognizer.state")
    replace(extras, "    private func tapped(at location: CGPoint?) {",
            "    private func tapped(at location: CGPoint?) {\n        guard !TouchMouseGate.padOverlay else { return }")
    replace("BCDMenuMore", 'title: "A touch that misses the controls",', 'title: "隐藏手柄后触摸模拟鼠标",')
    replace("BCDMenuMore", '"Automatic: it moves the mouse, except while the on-screen controller is shown. Never keeps the fingers for the controls alone."',
            '"显示虚拟手柄时，点按、拖动和多指触摸都不会操作鼠标。隐藏手柄或使用键鼠布局后，此设置生效。"')
