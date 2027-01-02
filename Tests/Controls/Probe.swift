// SPDX-License-Identifier: GPL-3.0-only
// Simulator fixture. run.py inserts the restored handlers, without loading a game.
import SwiftUI
import UIKit
import GameController

@MainActor enum Trace {
    static var counts = [String: Int]()
    static weak var label: UILabel?
    static var buttonAt: TimeInterval?
    static var keys = [Int32]()
    static var edges: [String]?
    static func hit(_ kind: String, value: Int? = nil) {
        if edges != nil, ["down", "up", "rightDown", "rightUp", "move", "wheel"].contains(kind) {
            edges?.append(kind)
        }
        counts[kind] = value ?? counts[kind, default: 0] + 1
        label?.accessibilityValue = counts.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
    }
}

@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var current: UUID? = UUID()
    var desktopHome = false
    var blocksGameplayTouch = false
    let menu = false, launching = false
    let deckBar = (visible: false, folded: false)
    let menuButtonRect = CGRect.zero, performanceRect = CGRect.zero
}
enum ControlPresetsModel { static let enabled = true }
@MainActor final class TouchControlsModel {
    static let shared = TouchControlsModel()
    var visible = true, editing = false, sessionPanel = false
    var deckHasPad: Bool { controls.contains { $0.action.padName != nil } }
    let deckBarRect = CGRect.zero
    var controls = [TouchControl]() { didSet { deckHitMap.invalidate() } }
    var sizeScale = 1.0
    private var deckHitMap = DeckPadHitMap()
    // WINDOW_HIT
}
extension BCDTouchFeel {
    static let controlsHidden = false, floatingSticks = false
}
enum MadeiraConfig {
    static func gameValue(_ key: String) -> String? { nil }
    static func get(_ key: String) -> String? { nil }
}
struct LogStore {
    static let shared = Self()
    func log(_ s: String) {}
}
@MainActor enum BCDTVOutputLive { static var window: UIWindow? }
enum BCDFoldable { static let active = false }
struct FoldTabletop {
    static let shared = Self()
    let bottom: CGRect? = nil
}
enum BCDTabletopTouchpad {
    static let on = false
    static func owns(_ p: CGPoint, below: CGRect, on: Bool) -> Bool { false }
}
@MainActor struct BCDTouchFeelModel {
    static let shared = Self()
    func gameTouched() {
        let delay = UserDefaults.standard.double(forKey: "takeover")
        if delay > 0, Trace.counts["armed"] == nil {
            Trace.hit("armed")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                TouchControlsModel.shared.visible = true
                TouchMouseGate.refresh()
                Trace.hit("locked")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                    TouchControlsModel.shared.visible = false
                    TouchMouseGate.refresh()
                    Trace.hit("unlocked")
                }
            }
        }
    }
}
enum Stage { case began, moved, ended, cancelled }
enum GestureKind { case tap2, tap3 }
@MainActor enum BCDTouchExtras {
    static func replaces(_ gesture: GestureKind) -> Bool { false }
    static func cancelForPad() {}
    static func filter(_ view: UIView, _ t: Set<UITouch>, _ s: Stage) -> Set<UITouch>? {
        Trace.hit("extras")
        return t
    }
}
enum RelativeMode { case off }
@MainActor final class HardwareInput {
    static let shared = HardwareInput()
    static let activeRelativeCursorMode = RelativeMode.off
    static func isPointerEvent(_ event: UIEvent?) -> Bool { false }
    let pointerHeldByProgram = false
    func interceptTouches(_ t: Set<UITouch>, _ event: UIEvent?, _ s: Stage) -> Bool { false }
    func noteTouchCursor(x: Int32, y: Int32, directProfile: Bool = false) {}
    func stickMoved() {}
}
@MainActor final class InputSettings {
    static let shared = InputSettings()
    let mode = UserDefaults.standard.string(forKey: "pointer") ?? ""
    var touchMode: Bool { mode == "touch" }
    var directTouch: Bool { mode == "direct" }
    var relative: Bool { mode == "relative" }
    let disableLookScroll = false, accelLook = false, accelTrackpad = false
    let sensAbs = 1.0, sensRel = 1.0
}

@MainActor func winios_post_touch_down(_ x: Int32, _ y: Int32) { Trace.hit("down") }
@MainActor func winios_post_touch_up(_ x: Int32, _ y: Int32) { Trace.hit("up") }
@MainActor func winios_post_touch_move(_ x: Int32, _ y: Int32) { Trace.hit("move") }
@MainActor func winios_cursor_move(_ x: Int32, _ y: Int32) { Trace.hit("cursor") }
@MainActor func winios_post_key(_ code: Int32, _ down: Int32) {
    Trace.keys.append(down == 1 ? code : -code)
    if down == 1 { Trace.hit("lastKey", value: Int(code)) }
    Trace.hit(down == 1 ? "keyDown" : "keyUp")
    if Trace.keys == [17, 49, -49, -17] { Trace.hit("chord") }
}
@MainActor func winios_pointer(_ x: Int32, _ y: Int32, _ flags: UInt32, _ data: UInt32) {
    Trace.hit("pointer")
    if flags == 1, x != 0 || y != 0 { Trace.hit("relative") }
    if flags & 2 != 0 {
        if Trace.buttonAt != nil { Trace.hit("overlap") }
        Trace.buttonAt = ProcessInfo.processInfo.systemUptime
        Trace.hit("down")
    }
    if flags & 4 != 0 {
        if let start = Trace.buttonAt {
            Trace.hit("pulseMS", value: Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
        }
        Trace.buttonAt = nil
        Trace.hit("up")
    }
    if flags & 8 != 0 { Trace.hit("rightDown") }
    if flags & 16 != 0 { Trace.hit("rightUp") }
    if flags & 32 != 0 { Trace.hit("middleDown") }
    if flags & 64 != 0 { Trace.hit("middleUp") }
    if flags & 0x800 != 0 { Trace.hit("wheel", value: (Trace.counts["wheel"] ?? 0) + Int(Int32(bitPattern: data)) / 120) }
}
func winios_screen_size(_ w: inout Int32, _ h: inout Int32) { w = 1920; h = 1080 }

// TOUCH_GATE

final class MetalBackedView: UIView, DeckInputTarget {
    func canRequestQuit() -> Bool { window?.isKeyWindow == true }
    func requestQuit() { Trace.hit("macQuit") }
    func setControllerActive(_ active: Bool) { Trace.hit("macPad", value: active ? 1 : 0) }
    func canPoint() -> Bool { true }
    func point(at p: CGPoint) { Trace.hit("macPoint") }
    func touchKey(_ code: UInt16, characters: String, pressed: Bool) {
        if pressed { Trace.hit("lastKey", value: Int(code)) }
        Trace.hit(pressed ? "macKeyDown" : "macKeyUp")
    }
    func touchModifier(_ usage: UInt32, pressed: Bool) {
        Trace.hit(pressed ? "modifierDown" : "modifierUp", value: Int(usage))
    }
    func touchButton(_ button: UInt32, pressed: Bool) {
        Trace.hit(pressed ? "macDown" : "macUp")
        Trace.hit("macButton", value: Int(button))
        if pressed { Trace.hit("macButton\(button)") }
    }
    func scroll(_ delta: CGPoint) { Trace.hit("macScroll", value: Int(delta.y)) }
    func move(_ delta: CGPoint) { Trace.hit("macLook") }
    func touchInsertText(_ text: String) {}
    static weak var keyboardTarget: MetalBackedView?
    static var touchesSinceLaunch = 0 { didSet { Trace.hit("contacts", value: touchesSinceLaunch) } }
    func gameRect() -> CGRect {
        UserDefaults.standard.bool(forKey: "letterbox") ? bounds.insetBy(dx: bounds.width * 0.2, dy: 0) : bounds
    }
    func mapTouch(_ t: UITouch) -> (Int32, Int32) { mapPoint(t.location(in: self)) }
    func mapPoint(_ p: CGPoint) -> (Int32, Int32) { (Int32(p.x), Int32(p.y)) }
    static func refreshDisplayMode(reason: String) {}
    func updateTVNote() {}
    // TV_CALLBACK
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // WINDOW_OBSERVERS
    }
    // POINTER_METHODS
}

@MainActor final class ProbeSink: DeckPadSink, BCDTouchInput {
    var state = TouchGamepadState()
    func send(_ event: BCDTouchEvent) {
        Trace.hit("intentional")
        guard Trace.counts["padWidth"] != nil else { return }
        switch event {
        case let .key(code, down): Trace.hit("key\(code)" + (down ? "+" : "-"))
        case let .mouse(flags): Trace.hit("mouse\(flags)")
        case .toggleKeyboard: Trace.hit("toggleKeyboard")
        case .wheel: break
        }
    }
    func padSurface(control: UUID, name: String, changed: @escaping (CGSize, Bool) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed))
    }
    func floatingPadSurface(control: UUID, name: String, diameter: CGFloat, follow: Bool,
                            changed: @escaping (CGSize, Bool) -> Void, landed: @escaping (CGSize?) -> Void) -> AnyView {
        AnyView(TouchPadSurface(sink: self, control: control, action: name, changed: changed,
                                floatDiameter: diameter, floatFollow: follow, landed: landed))
    }
    func touch(owner: UUID, control: UUID, value: GamepadSample?) {
        state.update(owner: owner, control: control, value: value)
        let v = state.sample
        if control == DeckRacePreferences.windows.control {
            Trace.hit("gas", value: Int(v.rt))
            Trace.hit("brake", value: Int(v.lt))
            if v.lt != 0 && v.rt != 0 { Trace.hit("overlap") }
            if v.lt > 0 { Trace.hit("braked") }
            if v.rt > 0 && v.rt < 255 { Trace.hit("feathered") }
            if v.lx < -16000 { Trace.hit("turnedLeft") }
            if v.lx > 16000 { Trace.hit("turnedRight") }
            if v.buttons & 0x1000 != 0 { Trace.hit("handbrake") }
        }
        if Trace.counts["padWidth"] != nil {
            // Decode the delivered sample independently of the expected tap target.
            if let button = TouchPadAction.buttons.first(where: { $0.value == v.buttons }) { Trace.hit(button.key) }
            if v.lt == 255 { Trace.hit("LT") }
            if v.rt == 255 { Trace.hit("RT") }
            if v.lx > 0 { Trace.hit("LS") }
            if v.rx < 0 { Trace.hit("RS") }
            if value == nil && !state.hasActiveTouches { Trace.hit("released") }
        }
        if v.rt > 0 { Trace.hit("trigger") }
        if v.rx != 0 || v.ry != 0 {
            Trace.hit("right")
            Trace.hit("peak", value: max(Trace.counts["peak"] ?? 0, Int(hypot(Double(v.rx), Double(v.ry)))))
        }
        if v.lx != 0 || v.ly != 0 { Trace.hit("left") }
        if value != nil && v == GamepadSample() && Trace.counts["right"] != nil { Trace.hit("rest") }
        Trace.hit("neutral", value: v == GamepadSample() ? 1 : 0)
    }
}

// Count full UIKit / SwiftUI hit tests separately from the window's shape check.
class ProbeHostingView: UIView {
    weak var rootViewController: UIViewController?
    var traversals = 0
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        traversals += 1
        return super.hitTest(point, with: event)
    }
}

final class PadOverlay: ProbeHostingView {
    // WINDOW_ROUTE
}

final class ProbeController: UIViewController {
    let input = ProbeSink()
    let overlay = PadOverlay()
    let game = MetalBackedView()
    let status = UILabel()
    private var fullPad: UIHostingController<BCDTouchLayer>?
    private var wheel: UIHostingController<DeckRaceOverlay>?
    private var lastScreen: ControlPresetScreen?
    weak var macSurface: UIView?
    private var secondWindow: UIWindow?
    private let viewport = DeckControlViewport()

    /// Reproduce the cold-launch race with a second, non-key window that
    /// still has portrait bounds after the game has entered landscape.
    private func checkViewport(in game: UIWindow) {
        guard let scene = game.windowScene, game.bounds.width > game.bounds.height else { return }
        if let secondWindow {
            viewport.follow(game, overlay: secondWindow)
            return
        }
        let window = UIWindow(windowScene: scene)
        secondWindow = window
        window.windowLevel = .normal + 1
        let host = UIHostingController(rootView: GeometryReader { proxy in
            Button("Menu") { Trace.hit("menuTap") }
                .accessibilityIdentifier("farMenu")
                .position(x: proxy.size.width - 100, y: 80)
            Button("Pad") { Trace.hit("padTap") }
                .accessibilityIdentifier("farPad")
                .position(x: proxy.size.width - 105, y: proxy.size.height - 80)
        }.ignoresSafeArea())
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        window.frame = CGRect(x: 0, y: 0, width: game.bounds.height, height: game.bounds.width)
        // Some iPhone scenes immediately coerce the assigned frame back
        // to landscape. Establish the same stale coordinate space there
        // before exercising the production viewport repair and both taps.
        if window.bounds.width >= game.bounds.width {
            window.bounds.size = CGSize(width: game.bounds.height, height: game.bounds.width)
        }
        host.view.frame = window.bounds
        Trace.hit("stale", value: window.bounds.width < game.bounds.width ? 1 : 0)
        viewport.follow(game, overlay: window)
        viewport.check(window)
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, let root = window.rootViewController?.view else { return }
            let size = game.bounds.size
            if window.bounds.size == size, root.bounds.size == size, !window.isKeyWindow {
                Trace.hit("fitted")
            }
            // A late UIKit layout can restore a stale hosting view alone.
            root.frame.size = CGSize(width: size.height, height: size.width)
            self.viewport.check(window)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let params = UserDefaults.standard
        let profile = DeckPointerStyle(rawValue: params.string(forKey: "profile") ?? "") ?? .standard
        DeckPointerPreferences.shared.update {
            $0.style = profile
            if params.bool(forKey: "chord") { $0.map.bind(.left, to: .init(key: 49, modifier: .control)) }
        }
        let prefs = DeckStickPreferences.shared
        prefs.select("probe")
        prefs.update(DeckStickTuning(mode: params.bool(forKey: "swipe") ? .swipe : .stick))
        let pad = TouchControlsModel.shared
        pad.visible = !params.bool(forKey: "hidden")
        game.isMultipleTouchEnabled = true
        game.isAccessibilityElement = true
        game.accessibilityIdentifier = "game"
        game.accessibilityLabel = "Game surface"
        game.backgroundColor = .systemIndigo
        MetalBackedView.keyboardTarget = game
        view.addSubview(game)
        view.addSubview(overlay)
        let root: UIViewController
        if let mode = params.string(forKey: "raceMode").flatMap(DeckRaceTuning.Mode.init) {
            let race = DeckRacePreferences.windows
            race.update(.init(mode: mode))
            input.state.configure([race.control])
            let host = UIHostingController(rootView: DeckRaceOverlay(sink: input, preferences: race,
                                                                      layout: race.layout, tuning: race.tuning))
            host.safeAreaRegions = []
            wheel = host
            root = host
        } else if params.string(forKey: "testLayout") != nil {
            let host = UIHostingController(rootView: BCDTouchLayer(items: [], screen: .zero, input: input))
            host.safeAreaRegions = []
            fullPad = host
            root = host
        } else if profile == .crpg && !pad.visible && !params.bool(forKey: "never") {
            let host = UIHostingController(rootView: GeometryReader { g in
                DeckCRPGControls(preferences: .shared, bounds: CGRect(origin: .zero, size: g.size),
                                 insets: g.safeAreaInsets, nudge: DeckPointerWindows.nudge, send: DeckPointerWindows.assist)
            })
            host.safeAreaRegions = []
            root = host
        } else {
            for (name, x, y, size) in [("RS", 0.76, 0.70, 1.5), ("LS", 0.19, 0.70, 1.5), ("RT", 0.85, 0.38, 1.0)] {
                var c = TouchControl()
                c.action = .pad(name)
                c.scale = size
                c.nx = x
                c.ny = y
                pad.controls.append(c)
            }
            input.state.configure(Set(pad.controls.map(\.id)))
            let items = pad.controls.map(BCDTouchItem.init(stored:))
            let sink = input
            let host = UIHostingController(rootView: GeometryReader { g in
                BCDTouchLayer(items: items, screen: g.size, input: sink)
            })
            host.safeAreaRegions = []
            root = host
        }
        root.view.backgroundColor = .clear
        root.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.view.frame = overlay.bounds
        addChild(root)
        overlay.rootViewController = root
        overlay.addSubview(root.view)
        root.didMove(toParent: self)
        status.accessibilityIdentifier = "trace"
        status.isAccessibilityElement = true
        status.text = "Input probe"
        status.textColor = .white
        view.addSubview(status)
        Trace.label = status
        Trace.hit("ready")
        if params.bool(forKey: "mac") {
            if profile == .crpg {
                _ = DeckMacSession.prepareGamepad(for: 1086940)
                params.removeObject(forKey: "GLaDiOS.mac.pad.v1.1086940.visible")
                // Repeated runs on the same simulator must not inherit
                // the previous run's drag to the left edge.
                if !params.bool(forKey: "resumeProfile") {
                    params.removeObject(forKey: "GLaDiOS.pointer.v1.mac.1086940")
                }
            }
            // The argument domain would override writes made by the toolbar.
            if !params.bool(forKey: "resumeProfile") {
                params.removeObject(forKey: "GLaDiOS.pointer.v1.lab")
            }
            params.set(params.bool(forKey: "clientPrompt"), forKey: "iDeck.playBar.folded")
            if profile != .standard {
                let prefs = DeckPointerPreferences(defaults: params)
                prefs.select("lab")
                prefs.update { $0.style = profile }
            }
            params.set(!params.bool(forKey: "hidden"), forKey: "iDeck.pad.visible")
            pad.visible = false
            overlay.isHidden = true
            prefs.select("mac.probe", pointer: true)
            prefs.update(DeckStickTuning())
            DeckMacSession.attach(to: self, input: game)
            macSurface = view.subviews.last
            if params.bool(forKey: "clientPrompt") {
                DeckMacSession.updateService("测试桌面客户端提示", clientPrompt: true)
            }
        }
        TouchMouseGate.override = params.bool(forKey: "never") ? .off : .on
        TouchMouseGate.refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if ProcessInfo.processInfo.environment["DECK_TEST_MAC_KEYS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let game = self?.game { checkMacKeys(game) }
            }
        }
        if ProcessInfo.processInfo.environment["DECK_TEST_OUTPUT"] == "1" {
            Task { await checkOutputChanges(game) }
        }
        if UserDefaults.standard.bool(forKey: "lifetime") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.checkHitPath()
                if UserDefaults.standard.bool(forKey: "mac") { checkMacResize(self.game) }
                else { checkLifetime() }
            }
        }
    }
    private func checkHitPath() {
        let mac = UserDefaults.standard.bool(forKey: "mac")
        guard let layer = mac ? macSurface : overlay else { return }
        if !mac {
            let stick = CGPoint(x: layer.bounds.width * 0.19, y: layer.bounds.height * 0.70)
            guard overlay.hitTest(stick, with: nil) != nil else { return }
        }
        // The phone can still be in portrait during launch. Its D-pad extends
        // into the left third there, while the picture center stays clear.
        let p = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        let before = overlay.traversals
        var passive = 0
        for _ in 0..<1000 {
            let hit = layer.hitTest(p, with: nil)
            if mac ? hit === layer : hit == nil { passive += 1 }
        }
        Trace.hit("passive", value: passive)
        Trace.hit("traversals", value: overlay.traversals - before)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if ProcessInfo.processInfo.environment["DECK_TEST_VIEWPORT"] == "1", let source = view.window {
            checkViewport(in: source)
        }
        game.frame = view.bounds
        // XCTest spaces the fingers across the entire accessible frame.
        // Keep both contacts within the scene and clear of system edges.
        if macSurface != nil, UserDefaults.standard.bool(forKey: "hidden") {
            let target = game.bounds.insetBy(dx: game.bounds.width * 0.25, dy: game.bounds.height * 0.25)
            game.accessibilityFrame = UIAccessibility.convertToScreenCoordinates(target, in: game)
        }
        overlay.frame = view.bounds
        status.frame = CGRect(x: 32, y: 18, width: 180, height: 40)
        if let wheel, let edges = view.window?.safeAreaInsets {
            let race = DeckRacePreferences.windows
            let pad = DeckPadLayout(width: overlay.bounds.width, height: overlay.bounds.height, left: edges.left,
                                    right: edges.right, top: edges.top, bottom: edges.bottom)
            if race.pad != pad {
                race.pad = pad
                wheel.rootView = DeckRaceOverlay(sink: input, preferences: race, layout: race.layout, tuning: race.tuning)
                for (key, rect) in race.layout.frames {
                    Trace.hit("x." + key.rawValue, value: Int(rect.midX))
                    Trace.hit("y." + key.rawValue, value: Int(rect.midY))
                }
                Trace.hit("raceWidth", value: Int(pad.width))
            }
            return
        }
        guard let fullPad, let edges = view.window?.safeAreaInsets, !overlay.bounds.isEmpty else { return }
        let size = overlay.bounds.size
        let screen = ControlPresetScreen(width: size.width, height: size.height, left: edges.left,
                                         right: edges.right, top: edges.top, bottom: edges.bottom)
        guard screen != lastScreen else { return }
        lastScreen = screen
        let layout = UserDefaults.standard.string(forKey: "testLayout") ?? ""
        let controls: [TouchControl]
        if layout == "keyboard" {
            controls = ControlPresetLayout.keyboard(for: screen)
        } else if let name = ControlPresetLayout.Arrangement(rawValue: layout) {
            controls = ControlPresetLayout.arranged(name, for: screen)
        } else {
            precondition(layout == "xbox")
            controls = ControlPresetLayout.xbox(for: screen)
        }
        TouchControlsModel.shared.controls = controls
        input.state.configure(Set(controls.map(\.id)))
        TouchMouseGate.refresh()
        fullPad.rootView = BCDTouchLayer(items: controls.map(BCDTouchItem.init(stored:)), screen: size, input: input)
        Trace.counts = Trace.counts.filter { !["x.", "y.", "w.", "h."].contains(String($0.key.prefix(2))) }
        for c in controls {
            let name: String
            switch c.action {
            case .pad(let button): name = button
            case .key(let k): name = "key\(k)"
            case .joystickWASD: name = "WASD"
            case .mouseLeft: name = "leftClick"
            case .mouseRight: name = "rightClick"
            case .keyboardToggle: name = "keyboard"
            default: continue
            }
            let item = BCDTouchItem(stored: c)
            let d = BCDTouchGeometry.diameter(scale: item.scale, layoutScale: 1)
            let frame = BCDTouchGeometry.size(item.shape, diameter: d)
            Trace.counts["x." + name] = Int((c.nx * size.width).rounded())
            Trace.counts["y." + name] = Int((c.ny * size.height).rounded())
            Trace.counts["w." + name] = Int(frame.width.rounded())
            Trace.counts["h." + name] = Int(frame.height.rounded())
        }
        Trace.counts["padCount"] = controls.count
        Trace.counts["padPortrait"] = size.height > size.width ? 1 : 0
        Trace.counts["padHeight"] = Int(size.height.rounded())
        Trace.hit("padWidth", value: Int(size.width.rounded()))
    }
}

/// Only delivered to the local view methods. A repeatable multi-touch trace
/// exercises cases XCTest cannot express as simultaneous coordinates.
private final class Finger: UITouch {
    var point = CGPoint.zero
    var time = 1.0
    override var timestamp: TimeInterval { time }
    override var type: UITouch.TouchType { .direct }
    override func location(in view: UIView?) -> CGPoint { point }
}

// A saved keyboard layout can keep its UIKit views during a resize,
// including two different controls assigned to the same mouse or key.
@MainActor private func checkMacKeys(_ game: MetalBackedView) {
    for mouse in [false, true] {
        for external in [false, true] {
            for reuse in [false, true] {
                let down = mouse ? "macDown" : "macKeyDown", up = mouse ? "macUp" : "macKeyUp"
                let downs = Trace.counts[down] ?? 0, ups = Trace.counts[up] ?? 0
                let layout = DeckMacLayout(game: nil)
                layout.touch.target = game
                layout.resize(CGSize(width: 1133, height: 744), .zero)
                let old = BCDTouchKeyView(), fresh = reuse ? old : BCDTouchKeyView()
                for key in [old, fresh] {
                    key.configure(action: mouse ? .mouseLeft : .key(13), diameter: 50, own: nil,
                                  input: layout.touch, changed: { _, _ in })
                }
                let device = GCController.withExtendedGamepad()
                if let pad = device.extendedGamepad, external {
                    if mouse { pad.rightTrigger.setValue(1) } else { pad.buttonA.setValue(1) }
                    layout.touch.follow(pad)
                }
                let a = Finger(), b = Finger()
                old.touchesBegan([a], with: nil)
                layout.resize(CGSize(width: 1030, height: 744), .zero)
                fresh.touchesBegan([b], with: nil)
                old.touchesEnded([a], with: nil)
                layout.touch.follow(nil)
                let expected = external ? 1 : 2
                let held = Trace.counts[down] == downs + expected &&
                    (Trace.counts[up] ?? 0) == ups + expected - 1
                fresh.touchesEnded([b], with: nil)
                if held && Trace.counts[up] == ups + expected { Trace.hit("keyLifetime") }
            }
        }
    }
    Trace.hit("keyCheck")
}

private final class FingerEvent: UIEvent {
    var active = Set<UITouch>()
    override func touches(for view: UIView) -> Set<UITouch>? { active }
}

/// Keep a real UIKit view and its key window in place. Only the external
/// display's presence is simulated. Inspect edges before sending old lifts.
@MainActor private func checkOutputChanges(_ view: MetalBackedView) async {
    guard let window = view.window else { return }
    let prefs = DeckPointerPreferences.shared
    prefs.update { $0.map.holdMS = 200 }
    let old = Finger(), fresh = Finger()
    func start(_ finger: Finger) {
        finger.time = ProcessInfo.processInfo.systemUptime
        finger.point = CGPoint(x: 80, y: 80)
        view.touchesBegan([finger], with: nil)
    }
    func drag(_ finger: Finger) {
        finger.point.x += 50
        view.touchesMoved([finger], with: nil)
    }
    func lift(_ finger: Finger) { view.touchesEnded([finger], with: nil) }
    func display(_ tv: Bool) {
        BCDTVOutputLive.window = tv ? window : nil
        MetalBackedView.tvChanged()
    }
    func check(_ name: String, _ edges: [String] = [], keys: [Int32] = []) {
        if Trace.edges == edges && Trace.keys == keys { Trace.hit(name) }
        Trace.edges = []
        Trace.keys = []
    }
    // Let the timer fire after the window changes but before tvChanged.
    func delayedDisplay(_ tv: Bool, _ step: String) async {
        start(old)
        BCDTVOutputLive.window = tv ? window : nil
        try? await Task.sleep(for: .milliseconds(tv ? 350 : 600))
        check(step)
        MetalBackedView.tvChanged()
        lift(old)
    }
    Trace.edges = []
    await delayedDisplay(true, "lateHold")
    await delayedDisplay(false, "lateTrackpad")
    start(old)
    display(true)
    try? await Task.sleep(for: .milliseconds(300))
    lift(old)
    check("holdRevoked")
    start(fresh)
    lift(fresh)
    check("tvTap", ["down", "up"])
    start(old)
    display(false)
    try? await Task.sleep(for: .milliseconds(600))
    lift(old)
    check("tvHoldRevoked")
    start(old)
    display(true)
    display(false)
    lift(old)
    check("quickReturn")
    // A completed tap can still have a pending 40 ms button release.
    start(fresh)
    lift(fresh)
    check("tapDown", ["down"])
    display(true)
    check("flushTap", ["up"])
    display(false)

    start(old)
    drag(old)
    display(true)
    check("dropNow", ["down", "move", "up"])
    start(fresh)
    display(true) // Size change on the same display.
    try? await Task.sleep(for: .milliseconds(600))
    lift(old)
    check("tvDrag", ["down"])
    display(false)
    check("tvDropNow", ["up"])
    start(old)
    display(false)
    try? await Task.sleep(for: .milliseconds(300))
    lift(fresh)
    check("sameLocal", ["rightDown"])
    lift(old)
    check("localDrop", ["rightUp"])

    start(old)
    drag(old)
    NotificationCenter.default.post(name: UIWindow.didResignKeyNotification, object: window)
    check("focusDrop", ["down", "move", "up"])
    lift(old)
    start(old)
    drag(old)
    TouchControlsModel.shared.visible = true
    TouchMouseGate.refresh()
    check("padDrop", ["down", "move", "up"])
    display(true)
    TouchControlsModel.shared.visible = false
    TouchMouseGate.refresh()
    lift(old)
    check("padLift")

    display(false)
    DeckPointerWindows.key(17, true, layout: true)
    prefs.update { $0.map.bind(.hold, to: .init(key: 49, modifier: .control)) }
    start(old)
    try? await Task.sleep(for: .milliseconds(300))
    check("holdShortcut", keys: [17, 49])
    display(true)
    check("releaseShortcut", keys: [-49])
    lift(old)
    DeckPointerWindows.key(17, false, layout: true)
    check("releaseLayout", keys: [-17])
    display(false)
    prefs.update { $0.style = .standard }
    await delayedDisplay(true, "lateLegacy")
    display(false)
    start(old)
    display(true)
    try? await Task.sleep(for: .milliseconds(350))
    lift(old)
    check("legacyHold")
    display(false)
    start(old)
    drag(old)
    display(true)
    check("legacyDropNow", ["down", "move", "up"])
    display(false)
    lift(old)
    start(fresh)
    lift(fresh)
    check("legacyTap", ["down", "up"])

    // A keyboard layout and the trackpad can both hold the same button.
    // A display switch retires only the current finger's contribution.
    display(true)
    start(old)
    try? await Task.sleep(for: .milliseconds(600))
    check("trackpadDown", ["down"])
    DeckPointerWindows.button(2, layout: true)
    display(false)
    lift(old)
    check("layoutStillHeld")
    DeckPointerWindows.button(4, layout: true)
    check("layoutLift", ["up"])
    start(old)
    drag(old)
    check("legacyDown", ["down", "move"])
    DeckPointerWindows.button(2, layout: true)
    display(true)
    lift(old)
    check("legacyStillHeld")
    DeckPointerWindows.button(4, layout: true)
    check("legacyLift", ["up"])

    // A second finger may scroll or right-click before a trackpad drag
    // starts. After the hold resolves, the first finger owns the drop.
    let pair = FingerEvent()
    pair.active = [old, fresh]
    start(old)
    view.touchesBegan([fresh], with: pair)
    view.touchesEnded([old, fresh], with: nil)
    check("twoTap", ["rightDown", "rightUp"])
    start(old)
    try? await Task.sleep(for: .milliseconds(600))
    view.touchesBegan([fresh], with: pair)
    lift(old)
    check("dragOwner", ["down", "up"])
    lift(fresh)
    check("extraLift")
    display(false)
    Trace.hit("outputDone")
}

// Window changes need not resize the stick itself. Keep the actual
// responder in place across a layout reset, including its control ID.
@MainActor private func checkMacResize(_ game: MetalBackedView) {
    let layout = DeckMacLayout(game: nil)
    layout.touch.target = game
    layout.resize(CGSize(width: 1376, height: 1032), .zero)
    guard let id = layout.items.first(where: { $0.action.padName == "LS" })?.id else { return }
    let surface = TouchPadSurface(sink: layout.touch, control: id, action: "LS", changed: { _, _ in })
    guard let config = surface.body as? DeckPadSurface else { return }
    let stick = DeckPadView(frame: CGRect(x: 0, y: 0, width: 104, height: 104))
    stick.configure(config)
    let old = Finger(), fresh = Finger()
    stick.touchesBegan([old], with: nil)
    old.point.x = 70
    stick.touchesMoved([old], with: nil)
    guard Trace.counts["macKeyDown"] == 1, Trace.counts["macKeyUp"] == nil else { return }
    layout.resize(CGSize(width: 1032, height: 1376), .zero)
    guard layout.items.contains(where: { $0.id == id }), Trace.counts["macKeyUp"] == 1 else { return }
    old.point.x = -70
    stick.touchesMoved([old], with: nil)
    guard Trace.counts["macKeyDown"] == 1 else { return }
    stick.touchesBegan([fresh], with: nil)
    fresh.point.x = 70
    stick.touchesMoved([fresh], with: nil)
    stick.touchesEnded([old], with: nil)
    guard Trace.counts["macKeyDown"] == 2, Trace.counts["macKeyUp"] == 1 else { return }
    layout.resize(CGSize(width: 1376, height: 1032), .zero)
    guard Trace.counts["macKeyUp"] == 2 else { return }
    // A new contact can arrive before the old finger has moved or lifted.
    let next = Finger()
    stick.touchesBegan([next], with: nil)
    next.point.x = -70
    stick.touchesMoved([next], with: nil)
    stick.touchesEnded([fresh], with: nil)
    guard Trace.counts["macKeyDown"] == 3, Trace.counts["macKeyUp"] == 2 else { return }
    stick.touchesEnded([next], with: nil)
    if Trace.counts["macKeyUp"] == 3 { Trace.hit("macResize") }
}

@MainActor private func checkLifetime() {
    // An offset custom zone replaces the old stick footprint, including in
    // the lower controls region on a foldable screen.
    let window = TouchControlsModel()
    let screen = CGRect(x: 0, y: 0, width: 800, height: 800)
    let lower = CGRect(x: 0, y: 400, width: 800, height: 400)
    var item = TouchControl()
    item.action = .pad("RS")
    item.nx = 0.65
    item.ny = 0.5
    window.controls = [item]
    func hit(_ x: CGFloat, _ y: CGFloat) -> Bool {
        window.hitsInteractive(CGPoint(x: x, y: y), in: screen, topBar: false, controlsArea: lower)
    }
    guard hit(520, 600), !hit(280, 600), !hit(520, 200) else { return }
    item.zone = .init(w: 0.16, h: 0.24, ox: -0.30)
    window.controls = [item]
    guard !hit(520, 600), hit(280, 600), !hit(280, 200) else { return }
    item.action = .pad("RT")
    item.zone = nil
    window.controls = [item]
    guard hit(565, 600), !hit(280, 600) else { return }
    window.sizeScale = 0.5
    guard !hit(565, 600), hit(520, 600) else { return }
    Trace.hit("geometry")

    let sink = ProbeSink()
    let stick = DeckPadView(frame: CGRect(x: 0, y: 0, width: 96, height: 96))
    let trigger = DeckPadView(frame: stick.frame)
    let r = UUID(), b = UUID()
    sink.state.configure([r, b])
    func bind(_ view: DeckPadView, _ control: UUID, _ action: String, latch: Bool = false) {
        view.configure(DeckPadSurface(control: control, action: action, latches: latch,
            tuning: DeckStickTuning(), compensate: true, changed: { _, _ in }) { owner, p in
            sink.touch(owner: owner, control: control, value: p.map { TouchPadAction.sample(action, x: $0.x, y: -$0.y) })
        })
    }
    bind(stick, r, "RS")
    bind(trigger, b, "RT")
    let thumb = Finger(), stray = Finger(), other = Finger()
    stick.touchesBegan([thumb], with: nil)
    thumb.point.x = 28
    stick.touchesMoved([thumb], with: nil)
    let held = sink.state.sample.rx
    guard held > 0 else { return }
    stick.touchesBegan([stray], with: nil)
    stray.point.x = -200
    stick.touchesMoved([stray], with: nil)
    trigger.touchesBegan([other], with: nil)
    guard sink.state.sample.rx == held, sink.state.sample.rt == 255 else { return }
    stick.touchesCancelled([thumb], with: nil)
    stick.touchesMoved([stray], with: nil)
    guard sink.state.sample.rx == 0, sink.state.sample.rt == 255 else { return }
    stick.touchesEnded([stray], with: nil)
    trigger.touchesEnded([other], with: nil)
    guard sink.state.sample == GamepadSample() else { return }
    bind(trigger, b, "RT", latch: true)
    trigger.touchesBegan([other], with: nil)
    trigger.touchesEnded([other], with: nil)
    guard sink.state.sample.rt == 255 else { return }
    trigger.releaseAll()
    stick.touchesBegan([thumb], with: nil)
    thumb.point.y = 28
    stick.touchesMoved([thumb], with: nil)
    guard sink.state.sample.ry < 0 else { return }
    bind(stick, r, "LS")
    guard sink.state.sample == GamepadSample() else { return }
    Trace.hit("lifetime")
}

struct Harness: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ProbeController { ProbeController() }
    func updateUIViewController(_ view: ProbeController, context: Context) {}
}

@main struct InputProbe: App {
    var body: some Scene { WindowGroup { Harness().ignoresSafeArea() } }
}
