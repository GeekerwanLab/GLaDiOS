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
    code = code[:code.index(end)]
    # Keep the *existing* touch slot at rest when temporarily switching to
    # the pointer. This is independent of the launch-time player 1 reservation.
    for old, new in [
        ("!allowed.isEmpty && (acceptingInput || suspendedConnection)",
         "suspendedConnection || (!allowed.isEmpty && acceptingInput)"),
        ("configure(_ controls: Set<UUID>, acceptingInput: Bool = true)",
         "configure(_ controls: Set<UUID>, acceptingInput: Bool = true, keepConnected: Bool = false)"),
        ("Hiding/removing all controls disconnects.", "Hiding can optionally preserve the same slot."),
        ("controlsConnected && !controls.isEmpty && !acceptingInput",
         "controlsConnected && (controls.isEmpty ? keepConnected : !acceptingInput)"),
    ]:
        if code.count(old) != 1:
            raise ValueError("Unexpected touch controller connection policy: " + old)
        code = code.replace(old, new)
    return code + """
// A finger may still own a centered stick or a stationary swipe.
extension TouchGamepadState {
    var hasActiveTouches: Bool { !holds.isEmpty }
}
// UIKit delivery: App/Integration/DeckPadSurface.swift
"""


def key_lifetime(code):
    # The sender can outlive a Mac layout reset, including for two keys
    # bound to the same action. A late up belongs only to its original press.
    field = "    private weak var input: BCDTouchInput?"
    send = "self?.input?.send(event)"
    begin = "        guard finger == nil, let touch = touches.first else { return }"
    move = "        guard let finger, let touch = touches.first(where: { ObjectIdentifier($0) == finger })"
    for marker in (field, send, begin, move):
        if code.count(marker) != 1:
            raise ValueError("Unexpected key view input lifetime")
    code = code.replace(field, field + """
    private var deckPressGeneration = 0
    private var deckPressInput: BCDTouchInput? {
        input?.deckInputGeneration == deckPressGeneration ? input : nil
    }""")
    code = code.replace(send, "self?.deckPressInput?.send(event)")
    code = code.replace(begin, """        if let input, input.deckInputGeneration != deckPressGeneration {
            finish()
            deckPressGeneration = input.deckInputGeneration
        }
""" + begin)
    return code.replace(move, "        guard deckPressInput != nil else { finish(); return }\n" + move)


def layer(code):
    # The nonisolated == needs Sendable references for identity comparisons.
    for name in ("BCDTouchInput", "BCDTouchArranging"):
        declaration = f"@MainActor protocol {name}: AnyObject"
        if code.count(declaration) != 1 or declaration + " {" not in code:
            raise ValueError(f"Unexpected {name} declaration")
        code = code.replace(declaration, declaration + ", Sendable")

    code = key_lifetime(code)
    # Tall racing pedals need the short edge for both default and alternative
    # trigger labels. padLabel already receives that dimension as box.
    label = "box: size.height * 1.05"
    if code.count(label) != 2:
        raise ValueError("Unexpected trigger labels")
    code = code.replace(label, "box: box * 1.05")
    # Existing sinks keep their lifetime. Mac changes generation whenever
    # its mappings are reset, even when a control retains the same ID.
    source = "@MainActor protocol BCDTouchInput: AnyObject, Sendable {"
    code = code.replace(source, "extension BCDTouchInput { var deckInputGeneration: Int { 0 } }\n"
                        + source + "\n    var deckInputGeneration: Int { get }")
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
    # Keep keyboard layouts from undoing the same reservation as a pad.
    ancestor = "for g in s.gestureRecognizers ?? [] {"
    if code.count(ancestor) != 1:
        raise ValueError("Unexpected key surface gesture handling")
    code = code.replace(ancestor, "for g in s.gestureRecognizers ?? [] where !g.deckReservesMenuTouches {")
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


def keyboard_and_turbo(read, files, replace):
    # Repeat owners share one clock and one held key. The final lift can
    # fall in the up half of a cycle with no release left to deliver.
    replace("BCDTurbo", """    /// A control with this target went down; the original press goes on.
    mutating func press(_ target: Target, now: UInt64) {""",
            """    /// Forward only the first press for each repeating target.
    @discardableResult mutating func press(_ target: Target, now: UInt64) -> Bool {""")
    replace("BCDTurbo", """            h.refs += 1
            held[target] = h
        } else {
            held[target] = Held(since: now, refs: 1, down: true)
        }""", """            h.refs += 1
            held[target] = h
            return false
        }
        held[target] = Held(since: now, refs: 1, down: true)
        return true""")
    turbo = "BCDTurboLive"
    replace(turbo, """            keyTurbo.press(target, now: Self.now())
            startTouchTimer()
            return true""", """            let first = keyTurbo.press(target, now: Self.now())
            startTouchTimer()
            return first""")
    replace(turbo, "        self.title = title",
            """        if self.title != title || touchSettings != turbo { releaseKeys() }
        self.title = title""")
    replace(turbo, "    private func post(_ op: BCDKeyTurbo.Op)", "    @MainActor private func post(_ op: BCDKeyTurbo.Op)")
    replace(turbo, "winios_post_key(vk, op.down ? 1 : 0)", "DeckPointerWindows.key(vk, op.down, layout: true)")
    for side in ("left", "right"):
        flags = f"op.down ? BCDTouchEvent.{side}Down : BCDTouchEvent.{side}Up"
        replace(turbo, f"winios_pointer(0, 0, {flags}, 0)", f"DeckPointerWindows.button({flags}, layout: true)")

    # Keep Ctrl/Shift/Alt latched on the on-screen keyboard across gestures
    # that borrow the same modifier. Leave hardware and quit commands alone.
    for down, flag in [("true", 1), ("false", 0)]:
        for unit in ("Library", "BCDSessionLive"):
            replace(unit, f"winios_post_key(vk, {flag})", f"DeckPointerWindows.key(vk, {down})")
        replace("Library", f"if temporary {{ winios_post_key(0x10, {flag}) }}",
                f"if temporary {{ DeckPointerWindows.key(0x10, {down}) }}")
    replace("Library", "for key in held { winios_post_key(key, 0) }",
            "for key in held { DeckPointerWindows.key(key, false) }")
    extras = "BCDExtraKeysLive"
    step = "winios_post_key(step.vk, step.down ? 1 : 0)"
    if read(extras).count(step) != 2:
        raise ValueError("Unexpected extra key delivery")
    files[extras] = read(extras).replace(step, "DeckPointerWindows.key(step.vk, step.down)")


def local_layouts(read, files, section):
    """Keep the editor and per-game store. Omit the upstream layout file exchange."""
    settings = "BCDSettingsSections"
    section(settings, "    /// Round 604: a custom layout as a small file", "    /// The on-screen layout editor,", "")
    section(settings, "extension BCDControlsBackend {", "struct BCDControlsSettings<", "")
    section(settings, "                    if backend.canShareLayouts {",
            '                }\n                BCDSettingsActionRow(id: id("edit")', "")
    section("BCDSettingsLive", "    var canShareLayouts: Bool", "    func deleteLayout(", "")
    section("TouchControlPresets", "    /// A layout from a shared file", '    /// "New layout":', "")
    # The Xcode project still references these two compilation units. Keep
    # the upstream license headers without shipping a file picker or codec.
    for unit in ("BCDControlShareCore", "BCDControlShareLive"):
        header, gap, _ = read(unit).partition("\n\n")
        if not gap or "SPDX-License-Identifier:" not in header or "BCD Material:" not in header:
            raise ValueError(f"Unexpected layout source header in {unit}")
        files[unit] = header + "\n"


def racing(replace):
    """Present a transient wheel without writing over any stored controls."""
    content = "ContentView"
    replace("BCDSessionFeelLive", "        DeckStickPreferences.shared.select(game)",
            """        DeckStickPreferences.shared.select(game)
        DeckRacePreferences.windows.select(game, available: GamepadInput.touchEnabled)""")
    replace("BCDSessionFeelLive", "        DeckPointerPreferences.shared.select(nil)",
            """        DeckPointerPreferences.shared.select(nil)
        DeckRacePreferences.windows.select(nil)""")
    # Preserve the stored aiming profile, including its hold and inversion.
    replace("BCDGyroLive", "let on = wanted.isOn && playing && entry != nil",
            "let on = wanted.isOn && playing && entry != nil && !DeckRacePreferences.windows.enabled")
    replace("BCDTouchLayouts", "    let actions: BCDTouchMenuActions",
            "    let actions: BCDTouchMenuActions\n    @ObservedObject private var wheel = DeckRacePreferences.windows")
    replace("BCDTouchLayouts", "            if state.visible {\n                if state.layouts.enabled {",
            """            DeckRaceDisclosure(prefix: focusPrefix, preferences: wheel) {
                if !actions.menuState.visible { actions.setVisible(true) }
            }
            if state.visible {
                if state.layouts.enabled {""")
    replace("BCDTouchLayouts", "if let d = state.rightStickDiameter", "if !wheel.enabled, let d = state.rightStickDiameter")
    replace("BCDTouchLayouts", "if let size = state.layoutScale", "if !wheel.enabled, let size = state.layoutScale")
    replace("BCDTouchLive", "controllerLayout: model.deckHasPad,",
            "controllerLayout: model.deckHasPad || DeckRacePreferences.windows.enabled,")
    replace("BCDTouchLive", "        if on, let entry = library.activeEntry, inLibrarySession {",
            "        if on, !DeckRacePreferences.windows.enabled, let entry = library.activeEntry, inLibrarySession {")
    replace("BCDTouchLive", "    func editControls() {",
            "    func editControls() {\n        DeckRacePreferences.windows.turnOff()")
    replace("BCDTouchLive", "        return model.layoutID == id",
            "        if model.layoutID == id { DeckRacePreferences.windows.turnOff() }\n        return model.layoutID == id")
    replace("BCDTouchLive", "        if created {\n            if !editing { profileChanged() }",
            "        if created {\n            DeckRacePreferences.windows.turnOff()\n            if !editing { profileChanged() }")
    replace("GamepadInput", "        let allowed = Self.touchEnabled ? controls : []",
            "        deckTouchGeneration &+= 1\n        let allowed = Self.touchEnabled ? controls : []")
    replace("GamepadInput", "    @MainActor func configureTouch(",
            "    @MainActor private(set) var deckTouchGeneration = 0\n    @MainActor func configureTouch(")
    replace(content, "(model.visible && model.deckHasPad)",
            "(model.visible && (model.deckHasPad || DeckRacePreferences.windows.enabled))")
    replace(content, "    @ObservedObject private var deckPointerProfile = DeckPointerPreferences.shared",
            """    @ObservedObject private var deckPointerProfile = DeckPointerPreferences.shared
    @ObservedObject private var race = DeckRacePreferences.windows""")
    replace(content, "                    if (m.visible || m.editing) && !library.blocksGameplayTouch {",
            """                    if race.enabled, session, m.visible, !m.editing, !m.sessionPanel, !library.blocksGameplayTouch {
                        DeckRaceOverlay(sink: GamepadInput.shared, preferences: race,
                                        layout: DeckRaceLayout(pad, tuning: race.tuning), tuning: race.tuning)
                            .frame(width: area.width, height: area.height)
                            .offset(x: area.minX, y: area.minY)
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                            .opacity(library.opacity)
                    } else if (m.visible || m.editing) && !library.blocksGameplayTouch {""")
    replace(content, "            .onChange(of: pad, initial: true) { _, next in m.deckFitController(next) }",
            """            .onChange(of: pad, initial: true) { _, next in
                race.pad = next
                m.deckFitController(next)
            }
            .onChange(of: race.enabled) { _, _ in
                configureGamepad(landscape: landscape)
                BCDGyroLive.shared.refresh()
            }""")
    replace(content, "            .onChange(of: m.sessionPanel) { _, _ in TouchMouseGate.refresh() }",
            "            .onChange(of: m.sessionPanel) { _, _ in configureGamepad(landscape: landscape) }")
    replace(content, "        let ids = landscape && m.visible\n            ? m.controls.filter",
            """        let ids = landscape && m.visible
            ? race.enabled ? [race.control] : m.controls.filter""")
    replace(content, "        let accepting = !m.editing && !library.blocksGameplayTouch",
            "        let accepting = !m.editing && !m.sessionPanel && !library.blocksGameplayTouch")
    # Motion steering requires no finger. Exempt it from the idle touch
    # timeout and use exactly the same viewport as the rendered controls.
    replace(content, "        guard visible, !BCDTouchFeel.controlsHidden else { return false }",
            """        if visible, !editing, DeckRacePreferences.windows.enabled {
            let origin = (controlsArea ?? bounds).origin
            let point = CGPoint(x: p.x - origin.x, y: p.y - origin.y)
            return DeckRacePreferences.windows.layout.hit(point) != nil
        }
        guard visible, !BCDTouchFeel.controlsHidden else { return false }""")
    replace("BCDHUDLive", "let clear = [controls.visible ? controls.deckPadRevision : -1,",
            """let race = DeckRacePreferences.windows
        let clear = [race.enabled ? race.tuning.size : 0, controls.visible ? controls.deckPadRevision : -1,""")
    replace("BCDHUDLive", "            for control in controls.controls {",
            """            let race = DeckRacePreferences.windows
            if race.enabled { out += race.layout.obstacles(in: area) }
            for control in controls.controls where !race.enabled {""")


def integrate(read, files, replace, section):
    local_layouts(read, files, section)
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
        let game = "win." + (entry.steamAppID.map(String.init) ?? entry.id.uuidString)
        DeckStickPreferences.shared.select(game)
        DeckPointerPreferences.shared.select(game)
        orientationAtStart =''')
    replace("BCDSessionFeelLive", "        TouchMouseGate.override = nil", """        MetalBackedView.keyboardTarget?.deckUpdatePadLock(true)
        DeckPointerPreferences.shared.select(nil)
        TouchMouseGate.override = nil""")
    replace("BCDSessionFeelLive", "                    if menu { bcd_phone_rumble_stop() }",
            """                    if menu {
                        MetalBackedView.keyboardTarget?.deckUpdatePadLock(true)
                        bcd_phone_rumble_stop()
                    }""")
    replace("BCDTouchLayouts", "    var visible = true\n    var layouts = BCDTouchLayouts()",
            """    var visible = true
    var controllerLayout = true
    var pointerAllowed = true
    var rightStickDiameter: CGFloat? = 96
    var layouts = BCDTouchLayouts()""")
    replace("BCDTouchLive", "BCDTouchMenuState(visible: model.visible, layouts: layouts,",
            '''BCDTouchMenuState(visible: model.visible,
                          controllerLayout: model.deckHasPad,
                          pointerAllowed: (TouchMouseGate.override ?? TouchMouseGate.mode) != .off,
                          rightStickDiameter: model.controls.first { $0.action.padName == "RS" }.map(TouchControlsModel.diameter),
                          layouts: layouts,''')
    toggle = "            DeckPadToggle(visible: state.visible, prefix: focusPrefix) { actions.setVisible(!actions.menuState.visible) }"
    replace("BCDTouchLayouts", toggle, toggle + """
            DeckPointerDisclosure(prefix: focusPrefix, controller: state.visible && state.controllerLayout,
                                  allowed: state.pointerAllowed) {
                let current = actions.menuState
                if current.visible && current.controllerLayout && current.pointerAllowed { actions.setVisible(false) }
            }""")
    replace("BCDTouchLayouts", '                BCDTouchSliderRow(title: "Opacity", value: state.opacity,',
            '''                if let d = state.rightStickDiameter { DeckStickDisclosure(prefix: focusPrefix, diameter: d) }
                BCDTouchSliderRow(title: "Opacity", value: state.opacity,''')
    group = '            BCDSettingsGroup(title: "Pointer", footer: pointerNote) {'
    replace("BCDSettingsSections", group, group + '''
                BCDSettingsNotice(text: DeckPointerStyle.settingsHint, symbol: "hand.tap", color: BCDStyle.textSoft)''')
    # A failed save leaves the in-memory presets newer than the file.
    replace("TouchControlPresets", "    private(set) var readOnly = false", """    private(set) var readOnly = false
    private var pendingWrite = false
    private var verifyBeforeWrite = false
    private var savedData: Data?""")
    loaded = "            store = try ControlPresetStore.decoded(d)"
    replace("TouchControlPresets", loaded, loaded + "\n            savedData = d")
    # A keep-before-switch request must reach disk before publishing.
    # A failed proposal leaves any earlier unsaved edit pending for retry.
    replace("TouchControlPresets", "private func persist() -> Bool {",
            """private func persist(_ proposed: ControlPresetStore? = nil) -> Bool {
        let store = proposed ?? self.store""")
    replace("TouchControlPresets", """            try store.encoded().write(to: Self.url, options: .atomic)
            return true
        } catch {""", """            // Only a change already in memory should be retried on editor exit.
            if proposed == nil { pendingWrite = true }
            if verifyBeforeWrite {
                // A rejected keep request can be retried after an external change.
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
        return library.blocksGameplayTouch || model.editing || model.sessionPanel || (model.visible && model.deckHasPad)
    }

    static var override: Mode?
    static func refresh() { MetalBackedView.keyboardTarget?.deckUpdatePadLock(padOverlay) }
}

''')
    # Hit testing happens multiple times per tap. Inspect the controls once
    # per layout change, and only walk the hosting tree for actual presentations.
    controls = "    @Published var controls: [TouchControl] = [] { didSet { "
    replace(content, controls, controls + "updatePadLayout(); ")
    replace(content, "        needsDefaultLayout = !FileManager.default.fileExists(atPath: Self.url.path)",
            "        updatePadLayout()\n        needsDefaultLayout = !FileManager.default.fileExists(atPath: Self.url.path)")
    # A toolbar switch needs to release the old owner immediately. Move
    # its atomic file write off the UI thread, ordering later editor saves
    # on the same queue so an old snapshot can never replace a newer one.
    replace(content, "    @Published var visible = true               { didSet { save() } }",
            """    private(set) var deckHasPad = false
    private var deckHitMap = DeckPadHitMap()
    private func updatePadLayout() {
        deckHitMap.invalidate()
        deckHasPad = controls.contains { $0.action.padName.map(TouchPadAction.supported) ?? false }
    }
    @Published var visible = true { didSet { if oldValue != visible { save(afterSwitch: true) } } }""")
    # Keep the model's own snapshot expression, including any stored geometry.
    save = """    private func save() {
        guard !loading else { return }
        guard let d = try? JSONEncoder().encode(Saved(controls:"""
    queue = '    private static let deckSaves = DispatchQueue(label: "GLaDiOS.touch.saves", qos: .utility)\n'
    replace(content, save, queue + save.replace("save()", "save(afterSwitch: Bool = false)"))
    replace(content, """        else { return }
        try? d.write(to: Self.url, options: .atomic)
    }""", """        else { return }
        let url = Self.url
        let write: @Sendable () -> Void = { try? d.write(to: url, options: .atomic) }
        if afterSwitch { Self.deckSaves.async(execute: write) }
        else { Self.deckSaves.sync(execute: write) }
    }""")
    replace(content, "        if ControlPresetsModel.enabled, let root = rootViewController?.view,",
            "        if ControlPresetsModel.enabled, rootViewController?.presentedViewController != nil, let root = rootViewController?.view,")
    replace("GamepadInput", "    @MainActor func configureTouch(controls: Set<UUID>, acceptingInput: Bool = true) {",
            "    @MainActor func configureTouch(controls: Set<UUID>, acceptingInput: Bool = true, keepConnected: Bool = false) {")
    replace("GamepadInput", "touchState.configure(allowed, acceptingInput: acceptingInput)",
            "touchState.configure(allowed, acceptingInput: acceptingInput, keepConnected: keepConnected)")
    replace(content, "        GamepadInput.shared.configureTouch(controls: Set(ids), acceptingInput: accepting)",
            """        let keep = library.current != nil && !library.desktopHome && library.controllerMode != "keys"
            && GamepadInput.touchEnabled && DeckPointerPreferences.shared.profile.keepPad
        GamepadInput.shared.configureTouch(controls: Set(ids), acceptingInput: accepting, keepConnected: keep)""")
    replace(content, "    @State private var pinchBase: Double?",
            "    @ObservedObject private var deckPointerProfile = DeckPointerPreferences.shared\n    @State private var pinchBase: Double?")
    anchor = "                    if session && !m.editing { BCDSessionLiveLayer() }"
    replace(content, anchor, """                    if session, !m.visible, !m.editing, !library.blocksGameplayTouch, !m.sessionPanel,
                       fold.bottom == nil, BCDTVOutputLive.window == nil,
                       (TouchMouseGate.override ?? TouchMouseGate.mode) != .off,
                       deckPointerProfile.profile.map.sidebar != nil {
                        DeckCRPGControls(preferences: deckPointerProfile, bounds: bounds, insets: edges,
                                         nudge: DeckPointerWindows.nudge, send: DeckPointerWindows.assist)
                    }
""" + anchor)
    anchor = "        guard visible, !BCDTouchFeel.controlsHidden"
    replace(content, anchor, """        if !visible, DeckPointerPreferences.shared.hitsSidebar(p) { return true }
""" + anchor)
    replace(content, "            .onChange(of: m.visible) { _, _ in configureGamepad(landscape: landscape) }",
            """            .onChange(of: m.visible) { _, _ in configureGamepad(landscape: landscape) }
            .onChange(of: deckPointerProfile.profile.keepPad) { _, _ in configureGamepad(landscape: landscape) }
            .onChange(of: library.controllerMode) { _, _ in configureGamepad(landscape: landscape) }
            .onChange(of: library.current) { _, _ in configureGamepad(landscape: landscape) }
            .onChange(of: m.sessionPanel) { _, _ in TouchMouseGate.refresh() }""")
    replace(content, "        TouchMouseGate.padOverlay = accepting && !ids.isEmpty", "        TouchMouseGate.refresh()")
    replace(content, "GamepadInput.shared.configureTouch(controls: []); TouchMouseGate.padOverlay = false",
            "GamepadInput.shared.configureTouch(controls: []); MetalBackedView.keyboardTarget?.deckUpdatePadLock(true)")
    replace(content, "        guard let w = window else { return }   // detach: leave the host be",
            """        let notifications = NotificationCenter.default
        notifications.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
        notifications.removeObserver(self, name: UIWindow.didResignKeyNotification, object: nil)
        guard let w = window else { deckUpdatePadLock(true); return }
        notifications.addObserver(self, selector: #selector(deckInterrupted), name: UIApplication.willResignActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(deckInterrupted), name: UIWindow.didResignKeyNotification, object: w)
        deckUpdatePadLock(TouchMouseGate.padOverlay)""")
    replace(content, """    static func tvChanged() {
        guard let v = keyboardTarget else { return }
        v.updateTVNote()""", """    static func tvChanged() {
        guard let v = keyboardTarget else { return }
        v.deckSyncOutput()
        v.updateTVNote()""")
    replace(content, '            applyDisplayMode(reason: "layout")', '''            if deckViewportSize != bounds.size {
                deckViewportSize = bounds.size
                if !deckContacts.accepted.isEmpty { deckInterrupted() }
            }
            applyDisplayMode(reason: "layout")''')
    keyboard_and_turbo(read, files, replace)
    replace("BCDTouchLive", "case .key(let vk, let down): winios_post_key(vk, down ? 1 : 0)",
            "case .key(let vk, let down): DeckPointerWindows.key(vk, down, layout: true)")
    replace("BCDTouchLive", "case .mouse(let flags): winios_pointer(0, 0, flags, 0)",
            "case .mouse(let flags): DeckPointerWindows.button(flags, layout: true)")
    replace("BCDTouchLive", 'reason: "touch-on")\n        }', 'reason: "touch-on")\n        }\n        TouchMouseGate.refresh()')
    # A title can use mouse-look for the original mode and still select a
    # direct gesture profile. The physical mouse keeps its own cursor policy.
    replace("HardwareInput", """    func noteTouchCursor(x: Int32, y: Int32) {
        guard directCursorLive, !InputSettings.shared.relative else { return }""",
            """    func noteTouchCursor(x: Int32, y: Int32, directProfile: Bool = false) {
        guard directCursorLive, directProfile || !InputSettings.shared.relative else { return }""")
    replace("HardwareInput", """    private func renderCursor() {
        guard directCursorLive else { return }
        let rel = InputSettings.shared.relative""",
            """    private func renderCursor() {
        guard directCursorLive else { return }
        let rel = InputSettings.shared.relative && (!touchCursorActive || mouseInUse)""")
    # Preserve the explicit "Never" outside the virtual pad, including custom
    # gestures which intentionally precede the original pointer-only filter.
    replace(content, "guard TouchMouseGate.suppressing(touchpad: touchPointerMode, desktop: desktopMode) else { return touches }",
            "guard (TouchMouseGate.override ?? TouchMouseGate.mode) == .off else { return touches }")
    replace(content, """        let all = padGesture ? (event?.touches(for: self) ?? []) : (event?.allTouches ?? [])
        return all.filter { $0.phase != .ended && $0.phase != .cancelled }""",
            """        let all = event?.touches(for: self) ?? []
        return all.filter {
            $0.phase != .ended && $0.phase != .cancelled &&
                deckContacts.accepted.contains(ObjectIdentifier($0)) && !deckPointerIDs.contains(ObjectIdentifier($0)) &&
                !tmgSwallowed.contains(ObjectIdentifier($0))
        }""")
    for stage in ("began", "moved", "ended", "cancelled"):
        marker = f"        guard let touches = BCDTouchExtras.filter(self, touches, .{stage})"
        replace(content, marker, f"        guard let touches = deckFilter(touches, .{stage}, event) else {{ return }}\n" + marker)
    # Legacy clicks and delayed Pencil/radial releases can overlap a
    # layout press or a new drag after a display handoff.
    for unit, calls in (
        (content, ["flags, UInt32(bitPattern: data)", "down | F_ABS, 0", "up | F_ABS, 0"]),
        ("BCDTouchExtrasLive", [f"{edge} | Self.absolute, 0" for edge in ("down", "up", "Self.leftDown", "Self.leftUp")]),
    ):
        for args in calls:
            replace(unit, f"winios_pointer(x, y, {args})", f"DeckPointerWindows.post(x, y, {args})")
    radial = "BCDRadialLive"
    step = "winios_pointer(0, 0, step.flags, UInt32(bitPattern: step.data))"
    if read(radial).count(step) != 2:
        raise ValueError("Unexpected radial mouse delivery")
    files[radial] = read(radial).replace(step, step.replace("winios_pointer", "DeckPointerWindows.post"))
    # Capture the last actual contact position so the transition can release
    # a direct Windows drag without inventing a move or a new click.
    code = read(content)
    for stage in ("down", "move", "up"):
        original = "winios_post_touch_" + stage + "(x, y)"
        if original not in code:
            raise ValueError("Missing direct input hook: " + stage)
        code = code.replace(original, "deckTouch" + stage.title() + "(x, y)")
    files[content] = code
    output = (ROOT / "Runtime/Input/DeckPointerWindows.swift.inc").read_text()
    replace(content, "/// iPhone Duo's tabletop pose", output + "\n/// iPhone Duo's tabletop pose")
    anchor = "    // Direct touches that began while TouchMouseGate"
    replace(content, anchor, (ROOT / "Runtime/Input/DeckTouchGate.swift.inc").read_text() + "\n" + anchor)
    for timer in ("self.tmGeneration == gen", "self.touchGeneration == gen"):
        replace(content, timer, timer + ", self.deckOutputOnTV == self.onTV, !TouchMouseGate.padOverlay")
    # Use the same shapes as the Mac surface, including offset stick zones.
    # Keep the window origin separate for tabletop mode on a folding screen.
    replace(content, "    func hitsInteractive(_ p: CGPoint,", "    @MainActor func hitsInteractive(_ p: CGPoint,")
    anchor = "        let area = editing ? bounds : (controlsArea ?? bounds)\n"
    section(content, anchor, "\n    }\n}\n\n/// Click-through EXCEPT", anchor + '''        let local = CGPoint(x: p.x - area.minX, y: p.y - area.minY)
        return deckHitMap.contains(local, in: area.size, scale: sizeScale,
                                   swipe: DeckStickPreferences.shared.value.mode == .swipe,
                                   floating: BCDTouchFeel.floatingSticks, editing: editing,
                                   items: controls.map(BCDTouchItem.init(stored:)))''')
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
    # Preserve the menu/chord and keyboard chapters. The first two chapters
    # must describe the current gestures and controller ownership instead
    # of teaching an inactive trackpad or the obsolete tap-through policy.
    replace("BCDGestureHelp", "chord: BCDMenuChord) -> [BCDGestureHelpSection]",
            "chord: BCDMenuChord, custom: BCDGestureHelpSection? = nil, controller: Bool = false) -> [BCDGestureHelpSection]")
    replace("BCDGestureHelp", "[finger(pointer: pointer, desktop: desktop)]",
            "[custom ?? finger(pointer: pointer, desktop: desktop)]")
    replace("BCDGestureHelp", '''                "A touch that misses every control is the mouse as described above, unless the on-screen controller is shown: then it does nothing (Touches that miss the controls, in this tab, changes that).",
            ]))''', '''            ] + (controller ? [deckText("显示手柄时，触摸空白区域不会操作鼠标。",
                                       "Touching empty space leaves the mouse alone while the controller is visible.")] : [])))''')
    replace("BCDMenuMore", """        let sections = BCDGestureHelp.sections(pointer: pointer, desktop: desktop, touchControls: TouchControlsModel.shared.visible,
                                               chord: BCDFeelLive.chord)""",
            """        let controls = TouchControlsModel.shared
        let profile = DeckPointerPreferences.shared.profile
        let allowed = (TouchMouseGate.override ?? TouchMouseGate.mode) != .off
        var custom: BCDGestureHelpSection?
        if !allowed {
            custom = BCDGestureHelpSection(title: profile.style.title, lines: [DeckPointerStyle.disabledHint])
        } else if profile.style != .standard {
            var lines = profile.gestureHelp
            if controls.visible && controls.deckHasPad {
                lines.insert(deckText("点手指图标切到触控，点手柄图标切回。", "Tap the hand to switch to touch or the controller to switch back."), at: 0)
            }
            custom = BCDGestureHelpSection(title: profile.style.title, lines: lines)
        }
        let sections = BCDGestureHelp.sections(pointer: pointer, desktop: desktop, touchControls: controls.visible,
                                               chord: BCDFeelLive.chord, custom: custom, controller: controls.deckHasPad)""")
    replace("BCDMenuMore", '"Automatic: it moves the mouse, except while the on-screen controller is shown. Never keeps the fingers for the controls alone."',
            '"显示虚拟手柄时，点按、拖动和多指触摸都不会操作鼠标。隐藏手柄或使用键鼠布局后，此设置生效。"')
    racing(replace)
