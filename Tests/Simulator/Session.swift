// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

// The preview links the production display list but has no Wine process.
func winios_display_mode_changed(_ w: Int32, _ h: Int32) {}

// Opt in for layout snapshots only. A simulator cannot represent a live game.
struct DeckMediaLive: View {
    var body: some View {
        if UserDefaults.standard.bool(forKey: "DeckPreviewMedia") {
            DeckMediaStatus(hdr: true, audio: deckText("6 声道 → 空间音频", "6 Channels → Spatial Audio"))
        }
    }
}

extension DeckFramePicker {
    static var preview: Self {
        let defaults = UserDefaults.standard
        return Self(metal: !defaults.bool(forKey: "DeckNoFrameFX"), video: true,
                    lossless: defaults.bool(forKey: "DeckLSReady"))
    }
}

@MainActor private final class RacePreviewSink: DeckPadSink {
    static let shared = RacePreviewSink()
    private(set) var sample = GamepadSample()
    func touch(owner: UUID, control: UUID, value: GamepadSample?) {
        sample = value ?? GamepadSample()
    }
}

/// Simulator-only driver. State is confined to the sample, which has no Wine,
/// real keyboard bridge, Steam or layout store.
struct DeckPlayLive: View {
    let viewport: CGSize
    let insets: EdgeInsets
    let performance: BCDHUDFeed?
    let report: (CGRect) -> Void
    let menu: () -> Void
    @State private var bar = CGRect.zero
    @StateObject private var pad = BCDTouchPreviewModel()
    @ObservedObject private var race = DeckRacePreferences.windows
    @State private var picker = false
    @State private var keyboard = false

    var body: some View {
        let area = CGRect(origin: .zero, size: viewport)
        let layout = DeckRaceLayout(area: area, viewport: viewport, insets: insets, tuning: race.tuning)
        let driving = race.enabled && !pad.deckEditing && !picker && !keyboard
        let obstacles = !pad.visible ? [] : driving ? layout.obstacles(in: area)
            : DeckPlayLayout.controls(pad.items, scale: pad.layoutScale, area: area)
        ZStack(alignment: .top) {
            if pad.visible && driving {
                DeckRaceOverlay(sink: RacePreviewSink.shared, preferences: race, layout: layout, tuning: race.tuning)
            } else if pad.visible {
                BCDTouchLayer(items: pad.items, screen: viewport, layoutScale: pad.layoutScale,
                              opacity: pad.deckEditing ? 1 : pad.opacity, editing: pad.deckEditing,
                              selected: pad.selected, selectedIDs: pad.selectedIDs, input: pad, arranging: pad,
                              look: BCDTouchLookModel.shared.look)
            }
            if picker {
                BCDTouchLayoutPicker(layouts: pad.layouts, screen: viewport, actions: pad,
                                    close: { picker = false }, finished: { pad.deckEditing = $0; picker = false })
            } else if pad.deckEditing {
                BCDTouchEditor(state: pad.editorState, screen: viewport, insets: insets, actions: pad)
            } else {
                DeckPlayBar(viewport: viewport, insets: insets, visible: pad.visible, showsLayouts: pad.visible,
                            obstacles: obstacles, report: { bar = $0; report($0) }, keyboard: { keyboard.toggle() },
                            toggleVisible: { pad.visible.toggle() }, layouts: { picker = true }, edit: {
                    pad.visible = true
                    pad.deckEditing = true
                }, menu: menu)
                if keyboard {
                    BCDKeyboardBar(model: BCDKeyboardBarModel(), press: { _ in }, done: { keyboard = false })
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .onChange(of: obstacles + [bar], initial: true) { _, rects in
            guard let performance else { return }
            let occupied = rects.filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
            performance.avoid = { _ in occupied }
            performance.layoutRevision &+= 1
        }
        .onAppear {
            let args = UserDefaults.standard
            if let mode = args.string(forKey: "DeckSessionRace").flatMap(DeckRaceTuning.Mode.init) {
                race.update(DeckRaceTuning(mode: mode))
            }
            pad.deckEditing = args.bool(forKey: "DeckSessionEdit")
            pad.visible = race.enabled || pad.deckEditing || args.bool(forKey: "DeckSessionTouch")
        }
        .onChange(of: viewport, initial: true) { _, size in
            pad.configure(keys: false, screen: size, insets: insets)
        }
        .onChange(of: insets) { _, edges in
            pad.configure(keys: false, screen: viewport, insets: edges)
        }
    }
}

/// Use the in-game command pipe, not the hidden library's controller focus.
@MainActor enum DeckSessionWalk {
    static func start(_ model: BCDSessionMenuModel, _ focus: BCDFocus) {
        let defaults = UserDefaults.standard
        guard let input = defaults.string(forKey: "DeckSessionWalk"),
              let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let file = dir.appendingPathComponent("MenuWalk.json")
        let keys: [String: BCDSessionCommand] = [
            "up": .up, "down": .down, "left": .left, "right": .right,
            "a": .accept, "b": .back, "lb": .previousTab, "rb": .nextTab, "menu": .menu
        ]
        Task { @MainActor in
            var events = [[String: Any]]()
            @MainActor func record(_ key: String, done: Bool = false) {
                let id = focus.focused ?? ""
                let rect = focus.frame(of: id) ?? .zero
                let values = model.source.sections(.controls).flatMap(\.rows)
                let speed = values.compactMap { row -> Double? in
                    if row.id == "speed", case .slider(let speed, _, _, _) = row.kind { return speed }
                    return nil
                }.first ?? 0
                let playBar = values.compactMap { row -> Bool? in
                    if row.id == "deckBar", case .toggle(let on) = row.kind { return on }
                    return nil
                }.first
                let pointer = DeckPointerPreferences.shared.profile
                var event: [String: Any] = [
                    "pointerStyle": pointer.style.rawValue, "pointerTap": pointer.map[.tap].rawValue,
                    "pointerHold": pointer.map.holdMS, "pointerKeep": pointer.keepPad,
                    "pointerLeft": pointer.map.shortcut(.left)?.codes ?? [],
                    "pointerHelp": pointer.gestureHelp,
                    "stickMode": DeckStickPreferences.shared.value.mode.rawValue,
                    "stickSpeed": DeckStickPreferences.shared.value.sensitivity,
                    "raceMode": DeckRacePreferences.windows.tuning.mode.rawValue,
                    "raceLock": DeckRacePreferences.windows.tuning.lock,
                    "playBar": playBar.map { $0 ? 1 : 0 } ?? -1,
                    "key": key, "id": id, "active": focus.controllerActive,
                    "editing": focus.deckAdjusting ?? "", "speed": speed, "revision": model.revision,
                    "frame": [rect.minX, rect.minY, rect.width, rect.height],
                    "targets": focus.testActions, "done": done
                ]
                if input.contains("orientation="), let scene = UIApplication.shared.bcdAppScenes.first {
                    let bounds = scene.keyWindow?.bounds ?? .zero
                    event["window"] = [bounds.width, bounds.height]
                    event["orientation"] = scene.interfaceOrientation.rawValue
                    event["lock"] = BCDOrientationLock.shared.choice.rawValue
                    // UIApplication reports the Info.plist fallback. Query the installed
                    // delegate for this session. A missing callback must fail the test.
                    let app = UIApplication.shared
                    event["defaultMask"] = app.supportedInterfaceOrientations(for: scene.keyWindow).rawValue
                    event["mask"] = app.delegate?.application?(app, supportedInterfaceOrientationsFor: scene.keyWindow).rawValue ?? 0
                }
                events.append(event)
                try? JSONSerialization.data(withJSONObject: events).write(to: file, options: .atomic)
            }
            try? await Task.sleep(for: .milliseconds(1550))
            record("initial")
            let gap = defaults.bool(forKey: "DeckSessionRapid") ? 48 : 135
            for action in input.split(separator: ",").map(String.init) {
                if let key = keys[action] { model.commands.send(key) }
                else if action.hasPrefix("orientation=") {
                    // Exercise the real session policy with legacy saved words, including "off".
                    let word = String(action.dropFirst("orientation=".count))
                    let choice = BCDOrientationRules.effective(global: nil, game: word)
                    BCDOrientationLock.shared.begin(choice, playing: true)
                }
                else if action == "end-game" {
                    BCDOrientationLock.shared.end()
                    // Let the simulator test wait for release without forcing another rotation.
                    UIApplication.shared.bcdAppScenes.first?.keyWindow?.accessibilityIdentifier = "session.released"
                }
                else if action.hasPrefix("request-") {
                    let mask: UIInterfaceOrientationMask = switch action {
                    case "request-left": .landscapeLeft
                    case "request-right": .landscapeRight
                    default: .portrait
                    }
                    UIApplication.shared.bcdAppScenes.first?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
                }
                else if action.hasPrefix("touch=") {
                    // Invoke the control without first moving the controller ring to it.
                    focus.touched()
                    focus.activate(String(action.dropFirst("touch=".count)))
                }
                else if action.hasPrefix("focus=") {
                    let id = String(action.dropFirst(6))
                    if id.isEmpty { focus.preview(focused: nil) }
                    else if focus.hasControl(id) { focus.preview(focused: id) }
                }
                try? await Task.sleep(for: .milliseconds(action == "wait" ? 450 : gap))
                record(action)
            }
            try? await Task.sleep(for: .milliseconds(360))
            record("end", done: true)
        }
    }
}
