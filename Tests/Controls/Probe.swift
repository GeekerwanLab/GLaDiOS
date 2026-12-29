// SPDX-License-Identifier: GPL-3.0-only
// Simulator fixture. run.py inserts the restored handlers, without loading a game.
import SwiftUI
import UIKit

@MainActor enum Trace {
    static var counts = [String: Int]()
    static weak var label: UILabel?
    static func hit(_ kind: String, value: Int? = nil) {
        counts[kind] = value ?? counts[kind, default: 0] + 1
        label?.accessibilityValue = counts.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ")
    }
}

@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var current: UUID? = UUID()
    var desktopHome = false
}
@MainActor final class TouchControlsModel {
    static let shared = TouchControlsModel()
    var visible = true, editing = false
    let deckBarRect = CGRect.zero
    var controls = [TouchControl]()
    static func diameter(_ c: TouchControl) -> CGFloat { CGFloat(64 * c.scale) }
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
enum BCDTVOutputLive { static let window: UIWindow? = nil }
enum BCDFoldable { static let active = false }
struct FoldTabletop {
    static let shared = Self()
    let bottom: CGRect? = nil
}
enum BCDTabletopTouchpad {
    static let on = false
    static func owns(_ p: CGPoint, below: CGRect, on: Bool) -> Bool { false }
}
struct BCDTouchFeelModel {
    static let shared = Self()
    func gameTouched() {}
}
enum Stage { case began, moved, ended, cancelled }
enum GestureKind { case tap2, tap3 }
@MainActor enum BCDTouchExtras {
    static func replaces(_ gesture: GestureKind) -> Bool { false }
    static func cancelForPad() {}
    static func filter(_ view: UIView, _ t: Set<UITouch>, _ s: Stage) -> Set<UITouch>? {
        Trace.hit("extras")
        let delay = UserDefaults.standard.double(forKey: "takeover")
        if s == .began, delay > 0, Trace.counts["armed"] == nil {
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
        return t
    }
}
enum RelativeMode { case off }
@MainActor final class HardwareInput {
    static let shared = HardwareInput()
    static let activeRelativeCursorMode = RelativeMode.off
    func interceptTouches(_ t: Set<UITouch>, _ event: UIEvent?, _ s: Stage) -> Bool { false }
    func noteTouchCursor(x: Int32, y: Int32) {}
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
@MainActor func winios_pointer(_ x: Int32, _ y: Int32, _ flags: UInt32, _ data: UInt32) {
    Trace.hit("pointer")
    if flags & 2 != 0 { Trace.hit("down") }
    if flags & 4 != 0 { Trace.hit("up") }
}
func winios_screen_size(_ w: inout Int32, _ h: inout Int32) { w = 1920; h = 1080 }

// TOUCH_GATE

final class MetalBackedView: UIView, DeckInputTarget {
    func canRequestQuit() -> Bool { window?.isKeyWindow == true }
    func requestQuit() { Trace.hit("macQuit") }
    func setControllerActive(_ active: Bool) { Trace.hit("macPad", value: active ? 1 : 0) }
    func touchKey(_ code: UInt16, characters: String, pressed: Bool) {}
    func touchModifier(_ usage: UInt32, pressed: Bool) {}
    func touchButton(_ button: UInt32, pressed: Bool) { Trace.hit(pressed ? "macDown" : "macUp") }
    func scroll(_ delta: CGPoint) {}
    func move(_ delta: CGPoint) { Trace.hit("macLook") }
    func touchInsertText(_ text: String) {}
    static weak var keyboardTarget: MetalBackedView?
    static var touchesSinceLaunch = 0 { didSet { Trace.hit("contacts", value: touchesSinceLaunch) } }
    func mapTouch(_ t: UITouch) -> (Int32, Int32) { mapPoint(t.location(in: self)) }
    func mapPoint(_ p: CGPoint) -> (Int32, Int32) { (Int32(p.x), Int32(p.y)) }
    // POINTER_METHODS
}

@MainActor final class ProbeSink: DeckPadSink, BCDTouchInput {
    var state = TouchGamepadState()
    func send(_ event: BCDTouchEvent) { Trace.hit("intentional") }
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

final class PadOverlay: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        TouchControlsModel.shared.hitsInteractive(point, in: bounds)
    }
}

final class ProbeController: UIViewController {
    let input = ProbeSink()
    let overlay = PadOverlay()
    let game = MetalBackedView()
    let status = UILabel()
    private var fullPad: UIHostingController<BCDTouchLayer>?
    private var lastScreen: ControlPresetScreen?
    override func viewDidLoad() {
        super.viewDidLoad()
        let params = UserDefaults.standard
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
        if params.bool(forKey: "fullPad") {
            let host = UIHostingController(rootView: BCDTouchLayer(items: [], screen: .zero, input: input))
            host.safeAreaRegions = []
            fullPad = host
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
            // The argument domain would override writes made by the toolbar.
            params.set(params.bool(forKey: "clientPrompt"), forKey: "iDeck.playBar.folded")
            params.set(true, forKey: "iDeck.pad.visible")
            pad.visible = false
            overlay.isHidden = true
            prefs.select("mac.probe", pointer: true)
            prefs.update(DeckStickTuning())
            DeckMacSession.attach(to: self, input: game)
            if params.bool(forKey: "clientPrompt") {
                DeckMacSession.updateService("测试桌面客户端提示", clientPrompt: true)
            }
        }
        TouchMouseGate.override = .on
        TouchMouseGate.refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if UserDefaults.standard.bool(forKey: "lifetime") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { checkLifetime() }
        }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        game.frame = view.bounds
        overlay.frame = view.bounds
        status.frame = CGRect(x: 32, y: 18, width: 180, height: 40)
        guard let fullPad, let edges = view.window?.safeAreaInsets, !overlay.bounds.isEmpty else { return }
        let size = overlay.bounds.size
        let screen = ControlPresetScreen(width: size.width, height: size.height, left: edges.left,
                                         right: edges.right, top: edges.top, bottom: edges.bottom)
        guard screen != lastScreen else { return }
        lastScreen = screen
        let controls = ControlPresetLayout.xbox(for: screen)
        TouchControlsModel.shared.controls = controls
        input.state.configure(Set(controls.map(\.id)))
        TouchMouseGate.refresh()
        fullPad.rootView = BCDTouchLayer(items: controls.map(BCDTouchItem.init(stored:)), screen: size, input: input)
        Trace.counts = Trace.counts.filter { !$0.key.hasPrefix("x.") && !$0.key.hasPrefix("y.") }
        for c in controls {
            guard let name = c.action.padName else { continue }
            Trace.counts["x." + name] = Int((c.nx * size.width).rounded())
            Trace.counts["y." + name] = Int((c.ny * size.height).rounded())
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

@MainActor private func checkLifetime() {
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
