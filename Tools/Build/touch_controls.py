# SPDX-License-Identifier: GPL-3.0-only
"""Shared controller surface, per-title calibration and finger ownership."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def controller_preset(code):
    """Install the same geometry in the app and the standalone Mac host."""
    start = "    /// The built-in controller layout, using the editor's controller mappings:"
    end = "    /// The built-in keyboard-and-mouse layout,"
    if code.count(start) != 1 or code.count(end) != 1 or code.index(start) >= code.index(end):
        raise ValueError("Unexpected controller preset boundaries")
    return code[:code.index(start)] + """    static func xbox(for s: ControlPresetScreen, mirrored: Bool = false) -> [TouchControl] {
        let layout = DeckPadLayout(width: s.width, height: s.height, left: s.left, right: s.right,
                                   top: s.top, bottom: s.bottom)
        return layout.buttons(mirrored: mirrored).map {
            TouchControl(nx: $0.x, ny: $0.y, scale: $0.diameter / baseDiameter, action: .pad($0.name))
        }
    }

""" + code[code.index(end):]


def fit_controller(replace, section):
    content = "ContentView"
    live = "BCDTouchLive"
    fit = (ROOT / "Runtime/Input/DeckPadFit.swift.inc").read_text()
    replace(content, "    private var editBaseline: [TouchControl] = []",
            "    private(set) var editBaseline: [TouchControl] = []\n\n" + fit)
    # The editor and its Revert button must agree on the same baseline if
    # the window changes size before the first edit.
    section(live, "    /// The controls as they were when the editor opened", "    /// Initial normalized centres",
            "    private var baseline: [TouchControl] { model.editBaseline }\n")
    section(live, "    private var watch: AnyCancellable?", "    private var library: LibraryModel",
            "    private init() {}\n\n")
    replace("Library", "savedControls = controls.controls;", "savedControls = controls.deckStoredControls;")
    replace("Library", "controls.controls != savedControls", "controls.deckStoredControls != savedControls")
    replace("Library", "entry.controls = controls.controls", "entry.controls = controls.deckStoredControls")
    replace("Library", "entry.controlLayout = controls.layoutID", "entry.controlLayout = controls.deckStoredLayout")
    replace("TouchControlPresets", "syncSharedLayoutToGames(from: baseline, layoutID: id, to: m.controls, newLayoutID: nil)",
            "syncSharedLayoutToGames(from: m.deckSavedBaseline(baseline), layoutID: id, to: m.controls, newLayoutID: nil)")

    # The window ignores SwiftUI safe areas. Read the same insets as the
    # session bar and intersect them with the actual tabletop control region.
    anchor = "            let landscape = geo.size.width > geo.size.height || session"
    replace(content, anchor, anchor + """
            let edges = BCDSessionInsets.of(geo)
            let bounds = CGRect(origin: .zero, size: geo.size)
            let area = m.editing ? bounds : (fold.bottom ?? bounds)
            let pad = DeckPadLayout(width: area.width, height: area.height,
                                    left: max(0, edges.leading - area.minX),
                                    right: max(0, edges.trailing + area.maxX - bounds.maxX),
                                    top: max(0, edges.top - area.minY),
                                    bottom: max(0, edges.bottom + area.maxY - bounds.maxY))""")
    replace(content, "            .onChange(of: m.controls) { _, _ in configureGamepad(landscape: landscape) }",
            """            .onChange(of: pad, initial: true) { _, next in m.deckFitController(next) }
            .onChange(of: m.layoutID) { _, _ in m.deckFitController(pad) }
            .onChange(of: m.controls) { _, _ in
                m.deckFitController(pad)
                configureGamepad(landscape: landscape)
            }""")
    replace(content, "            .onChange(of: m.editing) { _, _ in configureGamepad(landscape: landscape) }",
            """            .onChange(of: m.editing) { _, _ in
                m.deckFitController(pad)
                configureGamepad(landscape: landscape)
            }""")

    # A rotation or a switch to the mirrored preset can move all 18 buttons
    # without changing their count. Keep the performance overlay in sync.
    replace("BCDHUDLive", "controls.visible ? controls.controls.count : -1",
            "controls.visible ? controls.deckPadRevision : -1")
    replace("BCDHUDLive", "        if controls.visible, viewport.width > viewport.height {",
            """        if controls.visible {
            let area = FoldTabletop.shared.bottom ?? CGRect(origin: .zero, size: viewport)""")
    replace("BCDHUDLive", "let x = CGFloat(control.nx) * viewport.width, y = CGFloat(control.ny) * viewport.height",
            "let x = area.minX + CGFloat(control.nx) * area.width, y = area.minY + CGFloat(control.ny) * area.height")
    replace(content, "    @Published var controls: [TouchControl] = [] { didSet { save() } }",
            "    @Published var controls: [TouchControl] = [] { didSet { deckPadRevision &+= 1; save() } }")
    replace(content, "Saved(controls: controls, visible: visible, opacity: opacity, layout: layoutID)",
            "Saved(controls: deckStoredControls, visible: visible, opacity: opacity, layout: deckStoredLayout)")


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
    default = '.foregroundStyle(Color.white.opacity(0.95 * opacity))'
    if code.count(default) != 1:
        raise ValueError("Unexpected stick label")
    code = code.replace(default, '.foregroundStyle((down ? paint.pressedLabel : DeckInk.shell).opacity(0.95 * opacity))')
    return code.replace(body, """    @ObservedObject private var deckSticks = DeckStickPreferences.shared

    var body: some View {
        let items = DeckPadAreas.presented(self.items, size: screen, swipe: !editing && deckSticks.value.mode == .swipe)
        ZStack(alignment: .topLeading) {
            if editing, arranging != nil {""")


def paint(code):
    # The empty stored value (.violet) follows the active profile. Its fill
    # may be bright amber, dark violet or a color chosen by the player.
    default = 'case .glow, .solid: return onLight ? Color(red: 0.1, green: 0.1, blue: 0.14) : Color.white'
    if code.count(default) != 2:
        raise ValueError("Unexpected pressed label and rim")
    return code.replace(default, '''case .glow, .solid:
            if look.accent == .violet { return BCDStyle.onAccent }
            return onLight || look.accent == .amber ? DeckInk.base : DeckInk.shell''')


def integrate(read, files, replace, section):
    presets = "TouchControlPresets"
    files[presets] = controller_preset(read(presets))
    section(presets, "        if a == .leftHanded {", "        var scale = 1.0",
            "        if a == .leftHanded { return xbox(for: screen, mirrored: true) }\n")
    replace(presets, "    /// The landscape screen the overlay is laid out on.",
            "    /// Use the current window. Landscape-only presets rotate it themselves.")
    replace(presets, "        return s.landscape", "        return s")
    fit_controller(replace, section)
    files["TouchGamepad"] = pad_state(read("TouchGamepad"))
    files["BCDTouchControls"] = layer(read("BCDTouchControls"))
    files["BCDTouchLookViews"] = paint(read("BCDTouchLookViews"))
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
    # A failed save leaves the in-memory presets newer than the file.
    replace("TouchControlPresets", "    private(set) var readOnly = false", """    private(set) var readOnly = false
    private var pendingWrite = false
    private var verifyBeforeWrite = false
    private var savedData: Data?""")
    loaded = "            store = try ControlPresetStore.decoded(d)"
    replace("TouchControlPresets", loaded, loaded + "\n            savedData = d")
    # Imports and keep-before-switch must reach disk before publishing.
    # A failed proposal leaves any earlier unsaved edit pending for retry.
    replace("TouchControlPresets", "private func persist() -> Bool {",
            """private func persist(_ proposed: ControlPresetStore? = nil) -> Bool {
        let store = proposed ?? self.store""")
    replace("TouchControlPresets", """            try store.encoded().write(to: Self.url, options: .atomic)
            return true
        } catch {""", """            // Only a change already in memory should be retried on editor exit.
            if proposed == nil { pendingWrite = true }
            if verifyBeforeWrite {
                // A rejected import or keep request can also be retried after an external change.
                let disk: Data?
                do { disk = try Data(contentsOf: Self.url) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { disk = nil }
                guard disk == savedData else {
                    log("write deferred: layout file changed")
                    return false
                }
            }
            let data = try store.encoded()
            try data.write(to: Self.url, options: .atomic)
            savedData = data
            pendingWrite = false
            verifyBeforeWrite = false
            return true
        } catch {
            verifyBeforeWrite = true""")
    replace("TouchControlPresets", "func keepCurrent() -> Bool {",
            "func keepCurrent(requireWrite: Bool = false) -> Bool {")
    replace("TouchControlPresets", """        store = s
        m.layoutID = id
        persist()""", """        guard !requireWrite || persist(s) else { return false }
        store = s
        m.layoutID = id
        if !requireWrite { persist() }""")
    replace("TouchControlPresets", """        guard case .created(let id) = s.save(name: name, controls: controls) else { return nil }
        store = s
        persist()""", """        guard case .created(let id) = s.save(name: name, controls: controls), persist(s) else { return nil }
        store = s""")
    keep = "        if keepCurrentFirst { presets.keepCurrent() }"
    for name, count in (("BCDTouchLive", 2), ("BCDSettingsLive", 1)):
        source = read(name)
        if source.count(keep) != count:
            raise ValueError(f"Unexpected keep-before-switch calls in {name}")
        failure = "return false" if name == "BCDTouchLive" else "return"
        files[name] = source.replace(keep, "        if keepCurrentFirst, !presets.keepCurrent(requireWrite: true) { " + failure + " }")
    # Leave the current question open when saving fails. Only a successful action closes the picker.
    replace("BCDTouchLayouts", "        question = nil\n        switch then {", "        switch then {")
    for signature, call in (("chooseLayout(_ id: String, keepCurrentFirst: Bool)", "chooseLayout(id, keepCurrentFirst: keep)"),
                            ("newLayout(keepCurrentFirst: Bool)", "newLayout(keepCurrentFirst: keep)")):
        for unit in ("BCDTouchLayouts", "BCDTouchLive"):
            replace(unit, "    func " + signature, "    @discardableResult func " + signature + " -> Bool")
        replace("BCDTouchLayouts", "            actions." + call,
                "            guard actions." + call + " else { return }\n            question = nil")
    chosen = "        if editing { model.editing = true } else { profileChanged() }"
    replace("BCDTouchLive", chosen, chosen + "\n        return model.layoutID == id")
    replace("BCDTouchLive", """        if presets.createLayout() {
            if !editing { profileChanged() }
        } else if editing {
            model.editing = true
        }""", """        let created = presets.createLayout()
        if created {
            if !editing { profileChanged() }
        } else if editing {
            model.editing = true
        }
        return created""")
    # These exits skip the custom layout save below. Retry the pending store only.
    for branch in ("        guard let id = m.layoutID else {", "        if ControlPresetStore.isBuiltIn(id) {"):
        replace("TouchControlPresets", branch, branch + "\n            if pendingWrite { persist() }")
    replace("TouchControlPresets", r'''        var s = store
        guard !readOnly, s.overwrite(id: id, controls: m.controls) else { return }
        store = s
        persist()
        log("saved custom layout controls=\(m.controls.count)")
        if baseline != m.controls {
            syncSharedLayoutToGames(from: baseline, layoutID: id, to: m.controls, newLayoutID: id)
        }''', r'''        guard !readOnly else { return }
        let controls = m.controls
        // A spelling-only change belongs in the layout file without resetting game profiles.
        func sameLabelBytes(_ other: [TouchControl]) -> Bool {
            zip(controls, other).allSatisfy {
                ($0.face?.text ?? "").utf8.elementsEqual(($1.face?.text ?? "").utf8)
            }
        }
        let semanticEdit = baseline != controls
        let edited = semanticEdit || !sameLabelBytes(baseline)
        guard edited || pendingWrite, let saved = store.user.first(where: { $0.id == id }) else { return }
        // Save As already updated the store. Still sync genuine edits to shared games.
        if edited && (saved.controls != controls || !sameLabelBytes(saved.controls)) {
            var s = store
            guard s.overwrite(id: id, controls: controls) else { return }
            store = s
            if persist() { log("saved custom layout controls=\(controls.count)") }
        } else if pendingWrite {
            // The restored screen can predate another game's edit. Retry only the store.
            persist()
        }
        if semanticEdit {
            syncSharedLayoutToGames(from: baseline, layoutID: id, to: controls, newLayoutID: id)
        }''')
    content = "ContentView"
    # The screen with the game owns both surfaces, even while a different
    # window handles controls or text input.
    replace(content, """        if host.superview !== home {
            host.removeFromSuperview()
            home.addSubview(host)
        }""", "        DeckPictureHost.place(host, in: home, above: self)")
    section("BCDTVOutputLive", "        if let tv {\n            if host.superview !== tv {",
            "        BCDTVOutput.shared.showsPicture = host.superview",
            """        let input = MetalBackedView.keyboardTarget
        pictureOnTV = tv != nil
        DeckPictureHost.place(host, in: tv ?? input?.window, above: input)
""")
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
