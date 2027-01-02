// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit
import GameController

#if IDECK_MAC_LAB
// The standalone Objective-C test host uses the same preference as its Swift controls.
@objc(DeckLabLanguage) final class DeckLabLanguage: NSObject {
    @objc static var usesChinese: Bool { DeckLanguage.isChinese }
    @objc static var backgroundColor: UIColor { UIColor(DeckInk.base) }
    @objc static var textColor: UIColor { UIColor(DeckInk.shell) }
}

// Palette and haptic preferences read by the shared controls. This target
// has no Windows library model, game dock or global controller singleton.
enum BCDStyle {
    static let ground = DeckInk.base, text = DeckInk.shell, lavender = DeckInk.muted
    static let onAccent = DeckInk.onAccent
    static let violet = DeckInk.active, fuchsia = DeckInk.ember, mint = DeckInk.success, alert = DeckInk.danger
}

enum BCDTouchFeel {
    static let tint: BCDTouchRGB? = nil
    static let haptics = true
}
#endif

@MainActor @objc(DeckMacSession) final class DeckMacSession: NSObject, DeckSessionBridge {
    private(set) static var controlGame: UInt32?
    private(set) static var padRoute = DeckMacPad.Route.native
    private(set) static var xbox: DeckMacGamepad?

    static func prepareGamepad(for game: UInt32) -> Bool {
        controlGame = game
        padRoute = DeckMacPad.route(game)
        xbox = DeckMacGamepad.prepare(enabled: padRoute == .xbox)
        return padRoute != .native
    }

    fileprivate static let windowWillClose = Notification.Name("GLaDiOSMacWindowWillClose")

    /// A game can return from its main loop without closing its AppKit
    /// windows. Retire every attached input surface before UIKit transfers
    /// focus, so that no final pad or key event re-enters the exited game.
    static func gameReturned(in scene: UIWindowScene) {
        guard controlGame != nil, padRoute != .native else { return }
        let windows = scene.windows.filter { window in
            window.rootViewController?.viewIfLoaded?.subviews.contains { $0 is DeckMacSurface } == true
        }
        xbox = DeckMacGamepad.prepare(enabled: false)
        for window in windows {
            NotificationCenter.default.post(name: windowWillClose, object: window)
        }
        for window in windows where !window.isHidden { window.isHidden = true }
    }

    static var controllerHelp: String {
        if padRoute == .xbox {
            return deckText("「完整手柄」和外接手柄共用一个 Xbox 手柄。按手柄键切换游戏提示。隐藏虚拟手柄后，外接手柄仍可使用。",
                            "Full Controller and your external controller share one Xbox controller. Press a gamepad button to switch prompts. Your external controller still works when you hide the on-screen controls.")
        }
        return deckText("完整手柄的左摇杆发送 WASD，右摇杆移动指针，RT 发送鼠标左键。",
                        "In Full Controller, the left stick sends WASD, the right stick moves the pointer and RT left-clicks.")
    }

    fileprivate static let serviceChanged = Notification.Name("GLaDiOSMacServiceChanged")
    fileprivate static var serviceNote: String?
    fileprivate static var clientPrompt = false

    static func updateService(_ note: String?, clientPrompt: Bool = false) {
        guard serviceNote != note || self.clientPrompt != clientPrompt else { return }
        serviceNote = note
        self.clientPrompt = clientPrompt
        NotificationCenter.default.post(name: serviceChanged, object: nil)
    }
    #if !IDECK_MAC_LAB
    static var session: DeckMacSessionInfo?
    static weak var deckLaunchScene: UIWindowScene?
    #endif
    static var usesPlayerMenu = false
    @objc static var usesUnrealReads = false
    @objc static var usesLegacyGL = false
    static var separatesTouchHover = false
    private(set) static var openedWindow = false
    static var firstWindow: (() -> Void)?
    static var issueHandler: ((Int32, Int32) -> Void)?

    static func runtimeIssue(_ kind: Int32, code: Int32) {
        issueHandler?(kind, code)
    }

    fileprivate static func presented() {
        guard !openedWindow else { return }
        openedWindow = true
        firstWindow?()
        firstWindow = nil
    }

    static func mode(panel: CGSize, pixelLimit: Int) -> CGSize {
        let mode = DeckDisplayPolicy.recommended(panel, pixelLimit: pixelLimit)
        return CGSize(width: mode.w, height: mode.h)
    }

    static func attach(to parent: UIViewController, input: UIView & DeckInputTarget) {
        let surface = DeckMacSurface(frame: parent.view.bounds)
        surface.isMultipleTouchEnabled = true
        let model = surface.model
        model.touch.gamepad = xbox
        model.touch.target = input
        surface.keyboard.target = input
        model.touch.keyboard = surface.keyboard
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let host = UIHostingController(rootView: DeckMacControls(model: model).environmentObject(model.pointer))
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        host.view.frame = surface.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addChild(host)
        surface.addSubview(host.view)
        surface.addSubview(surface.keyboard)
        parent.view.addSubview(surface)
        #if !IDECK_MAC_LAB
        DeckMenuHold.install(on: parent.view, delay: true, eligible: { [weak surface] point in
            guard let surface else { return false }
            return surface.model.canRecoverBar && !surface.model.bar.contains(point) && !surface.hitsControl(point)
        }, open: { [weak model] in model?.overlay.open() })
        #endif
        host.didMove(toParent: parent)
    }
}

/// Keep the toolbar and physical pointer available while the pad owns
/// fingers. An explicit client prompt can also use the space between keys.
private final class DeckMacSurface: UIView {
    let model = DeckMacLayout(game: DeckMacSession.controlGame)
    let keyboard = DeckKeyboard()
    private var roster = DeckPadRoster<GCController, GCExtendedGamepad>()
    private var profileTimer: Timer?
    private var clearQuitMessage: Task<Void, Never>?
    private var padObservers: [NSObjectProtocol] = []
    #if IDECK_MAC_LAB
    private var observesPad: Bool { DeckMacSession.padRoute != .native }
    #else
    private var observesPad: Bool { true }
    #endif

    override func layoutSubviews() {
        super.layoutSubviews()
        model.resize(bounds.size, safeAreaInsets)
    }
    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        let nc = NotificationCenter.default
        nc.removeObserver(self)
        stopMapping()
        model.touch.discardButtons()
        if let window {
            if #available(iOS 18.0, *), !window.interactions.contains(where: { $0 is GCEventInteraction }) {
                let claim = GCEventInteraction()
                claim.handledEventTypes = .gamepad
                window.addInteraction(claim)
            }
            nc.addObserver(self, selector: #selector(closing),
                           name: DeckMacSession.windowWillClose, object: window)
            nc.addObserver(self, selector: #selector(serviceChanged), name: DeckMacSession.serviceChanged, object: nil)
            if let target = model.touch.target {
                nc.addObserver(self, selector: #selector(quitDeclined(_:)),
                               name: Notification.Name("GLaDiOSMacQuitDeclined"), object: target)
            }
            serviceChanged()
            if !window.isHidden { DeckMacSession.presented() }
            nc.addObserver(self, selector: #selector(presented), name: UIWindow.didBecomeVisibleNotification, object: window)
            nc.addObserver(self, selector: #selector(interrupted), name: UIWindow.didResignKeyNotification, object: window)
            nc.addObserver(self, selector: #selector(interrupted), name: UIApplication.willResignActiveNotification, object: nil)
            if observesPad {
                nc.addObserver(self, selector: #selector(startMapping), name: UIWindow.didBecomeKeyNotification, object: window)
                nc.addObserver(self, selector: #selector(startMapping), name: UIApplication.didBecomeActiveNotification, object: nil)
                startMapping()
            }
        }
    }

    // Keep the game's native handlers intact. The integrated menu reads
    // controller state without assigning a handler or claiming a player.
    @objc private func startMapping() {
        guard profileTimer == nil, window?.isKeyWindow == true,
              UIApplication.shared.applicationState == .active else { return }
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect, .GCControllerDidBecomeCurrent] {
            padObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let pad = note.object as? GCController
                MainActor.assumeIsolated {
                    self?.refreshPad(joining: name == .GCControllerDidConnect ? pad : nil,
                                     leaving: name == .GCControllerDidDisconnect ? pad : nil)
                }
            })
        }
        // A profile can appear or be replaced after the connection event.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPad() }
        }
        profileTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        refreshPad()
    }

    private func refreshPad(joining: GCController? = nil, leaving: GCController? = nil) {
        guard profileTimer != nil, window?.isKeyWindow == true else { return }
        _ = roster.reconcile(GCController.controllers(), joining: joining, leaving: leaving,
                             profile: { $0.extendedGamepad })
        let current = GCController.current
        let preferred = roster.entries.first { $0.device === current }?.profile
        let pad = preferred ?? roster.entries.lazy.compactMap(\.profile).first
        if DeckMacSession.padRoute != .native { model.touch.follow(pad) }
        #if !IDECK_MAC_LAB
        model.overlay.activate(pad)
        #endif
    }

    @objc private func quitDeclined(_ note: Notification) {
        guard let target = model.touch.target, note.object as? UIView === target,
              let window, window === target.window, window.isKeyWindow, !window.isHidden,
              UIApplication.shared.applicationState == .active else { return }
        let message = deckText("游戏取消了退出请求，请在游戏内保存并退出。",
                               "The game declined to quit. Save and exit in the game.")
        clearQuitMessage?.cancel()
        model.quitMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
        clearQuitMessage = Task { @MainActor [weak model] in
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { model?.quitMessage = nil }
        }
    }

    private func stopMapping() {
        clearQuitMessage?.cancel()
        clearQuitMessage = nil
        if model.quitMessage != nil { model.quitMessage = nil }
        #if !IDECK_MAC_LAB
        model.overlay.suspend()
        #endif
        profileTimer?.invalidate()
        profileTimer = nil
        for observer in padObservers { NotificationCenter.default.removeObserver(observer) }
        padObservers.removeAll()
        roster = .init()
    }
    @objc private func serviceChanged() {
        model.serviceNote = DeckMacSession.serviceNote
        model.touch.servicePrompt(DeckMacSession.clientPrompt)
        #if !IDECK_MAC_LAB
        model.menu?.changed()
        #endif
    }
    @objc private func presented() { DeckMacSession.presented() }
    @objc private func closing() {
        #if !IDECK_MAC_LAB
        model.overlay.pageShown(nil)
        #endif
        NotificationCenter.default.removeObserver(self)
        stopMapping()
        model.touch.discardButtons()
    }
    @objc private func interrupted() {
        stopMapping()
        model.touch.interrupt()
        keyboard.resignFirstResponder()
    }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, bounds.contains(point) else { return nil }
        if model.touch.mappingPaused || model.editing || model.tuning != nil || model.bar.contains(point) {
            return super.hitTest(point, with: event)
        }
        if let event, event.type == .hover || event.type == .scroll || event.type == .transform ||
            !event.buttonMask.isEmpty || event.allTouches?.contains(where: { $0.type == .indirectPointer }) == true {
            return nil
        }
        if hitsControl(point) { return super.hitTest(point, with: event) }
        // Empty space over a pad has no SwiftUI actions. A passive hit here
        // cannot wake the guest mouse or begin a new gesture on the next lift.
        if model.touch.hasController { return model.touch.acceptsPromptTap ? nil : self }
        guard model.pointer.profile.style != .standard, !DeckMacSession.clientPrompt,
              event?.allTouches?.contains(where: { $0.type == .pencil }) != true,
              let target = model.touch.target, target.canPoint(),
              target.bounds.contains(convert(point, to: target)) else { return nil }
        return self
    }

    fileprivate func hitsControl(_ point: CGPoint) -> Bool {
        model.visible ? model.hitsControl(point, in: bounds.size) : model.pointer.hitsSidebar(point)
    }

    private func receive(_ touches: Set<UITouch>, _ phase: UITouch.Phase) {
        guard !model.touch.hasController, !model.editing, model.tuning == nil,
              model.pointer.profile.style != .standard else { return }
        model.touch.direct(touches, phase: phase, in: self, map: model.pointer.profile.map)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { receive(touches, .began) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { receive(touches, .moved) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { receive(touches, .ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { receive(touches, .cancelled) }
}

enum DeckLayoutKind: String, CaseIterable {
    // Legacy iDeck.pad.style stores these exact labels. Only the menu
    // should use the active language.
    case xbox = "完整手柄"
    case pc = "键盘和鼠标"
    case arrows = "方向键 + Z / X / C"

    var title: String {
        switch self {
        case .xbox: deckText(rawValue, "Full Controller")
        case .pc: deckText(rawValue, "Keyboard & Mouse")
        case .arrows: deckText(rawValue, "Arrows + Z / X / C")
        }
    }

    var storage: String {
        switch self {
        case .xbox: "controller"
        case .pc: "keyboard"
        case .arrows: "arrows"
        }
    }

    func controls(for screen: ControlPresetScreen) -> [TouchControl] {
        if self == .xbox { return ControlPresetLayout.xbox(for: screen) }
        let keys = ControlPresetLayout.keyboard(for: screen)
        guard self == .arrows else { return keys }
        // Keep the shared keyboard geometry and toolbar clearances. Use
        // named actions, independent of the order of the source controls.
        let change: [ControlAction: ControlAction] = [
            .joystickWASD: .joystickArrows,
            .key(0x20): .key(0x5A), .mouseRight: .key(0x58), .mouseLeft: .key(0x43),
            .key(0x46): .key(0x41), .key(0x52): .key(0x53), .key(0x45): .key(0x44),
            .key(0x51): .key(0x20)
        ]
        return keys.map { source in
            var control = source
            if let mapped = change[source.action] { control.action = mapped }
            return control
        }
    }
}

@MainActor final class DeckMacLayout: ObservableObject, BCDTouchArranging {
    let touch = DeckTouch()
    let commandForLabels: Bool
    let pointer: DeckPointerPreferences
    let racing: DeckRacePreferences
    enum Tuning { case stick, pointer, race }
    var bar = CGRect.zero
    #if !IDECK_MAC_LAB
    @Published var menu: BCDSessionMenuModel?
    @Published var movingHUD = false
    @Published var showsBar = true
    var auxiliary = false
    lazy var overlay = DeckMacMenu(layout: self)
    var canRecoverBar: Bool {
        !showsBar && !editing && tuning == nil && !movingHUD && !auxiliary && menu == nil &&
            touch.target?.window?.isKeyWindow == true
    }

    func syncInput() {
        touch.mappingPaused = menu != nil || movingHUD || auxiliary || editing || tuning != nil
    }
    #endif
    @Published var area = CGSize.zero
    @Published var insets = EdgeInsets()
    @Published var scale = 1.0
    @Published var items = [BCDTouchItem]() { didSet { hitMap.invalidate() } }
    @Published var selected: UUID?
    @Published var visible: Bool
    @Published var serviceNote: String?
    @Published fileprivate var quitMessage: String?
    @Published var editing = false
    @Published var tuning: Tuning?
    private(set) var kind: DeckLayoutKind
    private var baseline = [BCDTouchItem]()
    private var start = CGPoint.zero
    var changed: Bool { items != baseline }
    private let preferences: UserDefaults
    private let prefix: String
    private var key: String { prefix + kind.storage }

    private var hitMap = DeckPadHitMap()

    var driving: Bool { racing.enabled && touch.gamepad != nil }
    var raceLayout: DeckRaceLayout {
        DeckRaceLayout(area: CGRect(origin: .zero, size: area), viewport: area, insets: insets, tuning: racing.tuning)
    }

    var obstacles: [CGRect] {
        guard visible else { return [] }
        let bounds = CGRect(origin: .zero, size: area)
        return driving ? raceLayout.obstacles(in: bounds) : DeckPlayLayout.controls(items, scale: scale, area: bounds)
    }

    // Help and the floating bar must describe the same action, including
    // when a desktop-client prompt temporarily takes its place.
    var offersTouchSwitch: Bool {
        (!DeckMacSession.clientPrompt || pointer.profile.style != .standard) &&
            (driving || items.contains { $0.action.isPad })
    }

    var touchSwitchHelp: String {
        visible ? deckText("点悬浮栏的手指图标隐藏按键，点手柄图标切回。",
                           "Tap the hand icon on the floating bar to hide the controls. Tap the controller icon to bring them back.") :
                  deckText("手柄已隐藏。点悬浮栏的手柄图标可恢复按键。",
                           "The controller is hidden. Tap the controller icon on the floating bar to bring it back.")
    }

    func hitsControl(_ point: CGPoint, in size: CGSize) -> Bool {
        if driving && !editing { return raceLayout.hit(point) != nil }
        return hitMap.contains(point, in: size, scale: scale,
                               swipe: DeckStickPreferences.shared.value.mode == .swipe, items: items)
    }

    // Keep historical defaults as the starting point for every game.
    // Subsequent changes to one game's controls never rewrite that layout.
    init(game: UInt32?, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        racing = DeckRacePreferences(defaults: preferences)
        racing.select(game.map { "mac." + String($0) } ?? "lab", available: DeckMacSession.xbox != nil)
        pointer = DeckPointerPreferences(defaults: preferences)
        pointer.select(game.map { "mac." + String($0) } ?? "lab")
        commandForLabels = game == 1086940
        prefix = game.map { "GLaDiOS.mac.pad.v1." + String($0) + "." } ?? "iDeck.pad."
        // Slay the Spire 2 uses pointer taps for menus and cards. A full
        // virtual controller would consume them, even between the buttons.
        let saved = preferences.string(forKey: prefix + "style")
        let legacy = preferences.string(forKey: "iDeck.pad.style")
        let touchFirst = game == 2868840 || (game == 1086940 && saved == nil && legacy == nil)
        visible = preferences.object(forKey: prefix + "visible") as? Bool ??
            preferences.object(forKey: "iDeck.pad.visible") as? Bool ?? !touchFirst
        // DELTARUNE and its demo expect arrow keys and Z/X/C. An explicit
        // per-game or legacy layout still wins over this first-run preset.
        let initial: DeckLayoutKind = (game == 1671210 || game == 1690940) ? .arrows : .xbox
        kind = DeckLayoutKind.allCases.first { $0.storage == saved } ??
            DeckLayoutKind(rawValue: saved ?? legacy ?? "") ?? initial
    }

    func resize(_ size: CGSize, _ safe: UIEdgeInsets) {
        let edges = EdgeInsets(top: safe.top, leading: safe.left, bottom: safe.bottom, trailing: safe.right)
        guard size.width > 0, size.height > 0, size != area || edges != insets else { return }
        area = size
        insets = edges
        scale = min(1, min(size.width / 720, size.height / 360))
        if !editing || kind == .xbox { load(resizing: true) }
    }

    private func load(resizing: Bool = false) {
        let screen = ControlPresetScreen(width: area.width, height: area.height, left: insets.leading,
                                         right: insets.trailing, top: insets.top, bottom: insets.bottom)
        let data = preferences.data(forKey: key) ?? preferences.data(forKey: "iDeck.pad." + kind.storage)
        let saved = data.flatMap { try? JSONDecoder().decode([TouchControl].self, from: $0) }
        var source = saved ?? kind.controls(for: screen)
        // The full preset already fits this window. Compensate for the legacy
        // canvas scale only when creating it, keeping saved editor units intact.
        if saved == nil, kind == .xbox {
            let prior = editing ? baseline : items
            for i in source.indices {
                if scale < 1 { source[i].scale = BCDTouchGeometry.clampScale(source[i].scale / scale) }
                if resizing, prior.indices.contains(i), prior[i].action.padName == source[i].action.padName {
                    source[i].id = prior[i].id
                }
            }
        }
        let next = source.map(BCDTouchItem.init(stored:))
        if resizing && editing {
            // A dirty draft stays under the player's fingers. Revert should
            // still return to the right preset for the new window.
            guard saved == nil else { return }
            let pristine = !changed
            baseline = next
            guard pristine else { return }
        }
        items = next
        configureTouch()
    }

    func configureTouch() {
        touch.configure(visible ? items : [], wheel: visible && driving ? racing.control : nil)
    }

    func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        preferences.set(value, forKey: prefix + "visible")
        configureTouch()
    }
    func choose(_ layout: DeckLayoutKind) {
        racing.turnOff()
        kind = layout
        preferences.set(prefix == "iDeck.pad." ? kind.rawValue : kind.storage, forKey: prefix + "style")
        visible = true
        preferences.set(true, forKey: prefix + "visible")
        load()
    }
    func edit() {
        racing.turnOff()
        touch.keyboard?.resignFirstResponder()
        setVisible(true)
        touch.releaseButtons()
        baseline = items
        selected = nil
        editing = true
    }
    func revert() { items = baseline; selected = nil }
    func finish() {
        if changed, let data = try? JSONEncoder().encode(items.map(\.stored)) {
            preferences.set(data, forKey: key)
        }
        editing = false
        selected = nil
        load()
    }
    func add(_ action: BCDTouchAction) {
        let p = BCDTouchGeometry.addPosition(count: items.count)
        let item = BCDTouchItem(id: UUID(), x: p.x, y: p.y, scale: 0.8, action: action, padLink: nil)
        items.append(item)
        select(item.id)
    }
    func removeSelected() {
        items.removeAll { $0.id == selected }
        selected = nil
    }
    func select(_ id: UUID?) { selected = id }
    func beginDrag(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        select(id)
        start = CGPoint(x: item.x, y: item.y)
    }
    func drag(_ id: UUID, delta: CGSize, screen: CGSize) {
        guard screen.width > 0, screen.height > 0 else { return }
        move(id, x: start.x + delta.width / screen.width, y: start.y + delta.height / screen.height)
    }
    func move(_ id: UUID, x: Double, y: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let d = BCDTouchGeometry.diameter(scale: items[index].scale, layoutScale: scale)
        let size = BCDTouchGeometry.size(items[index].shape, diameter: d)
        items[index].x = max((insets.leading + size.width / 2) / area.width,
                             min(x, 1 - (insets.trailing + size.width / 2) / area.width))
        items[index].y = max((insets.top + size.height / 2) / area.height,
                             min(y, 1 - (insets.bottom + size.height / 2) / area.height))
    }
}

private struct DeckMacControls: View {
    @EnvironmentObject private var pointer: DeckPointerPreferences
    @ObservedObject var model: DeckMacLayout
    @ObservedObject private var racing: DeckRacePreferences

    init(model: DeckMacLayout) {
        self.model = model
        self.racing = model.racing
    }
    @State private var picking = false
    @State private var adding = false
    @State private var help = ""
    @State private var helping = false
    @State private var acknowledged: String?
    @State private var confirmQuit = false
    @State private var offersQuit = false

    private var overlayOwnsInput: Bool {
        #if IDECK_MAC_LAB
        false
        #else
        model.menu != nil || model.movingHUD
        #endif
    }

    private func showHelp() {
        #if !IDECK_MAC_LAB
        acknowledged = model.serviceNote
        model.overlay.open(tab: .tools, page: "help")
        #else
        model.touch.releaseButtons()
        var paragraphs = [String]()
        if let note = model.serviceNote { paragraphs.append(note) }
        offersQuit = model.serviceNote != nil && model.touch.target?.canRequestQuit() == true
        acknowledged = model.serviceNote
        let profile = model.pointer.profile
        if model.offersTouchSwitch {
            paragraphs.append(model.touchSwitchHelp)
        } else {
            paragraphs.append(deckText("展开悬浮栏，点手柄图标可显示或隐藏按键。",
                                       "Expand the floating bar and tap the controller icon to show or hide the buttons."))
        }
        if profile.style != .standard {
            paragraphs.append(([profile.style.title] + profile.gestureHelp).joined(separator: "\n"))
        }
        paragraphs.append(deckText("点四格图标选择触控方案或布局，点滑杆图标添加按键。",
                                   "Tap the grid icon to choose a touch profile or layout. Tap the sliders to add buttons."))
        paragraphs.append(offersQuit
            ? deckText("若一直卡在加载画面，可以请求游戏正常退出。游玩中请先保存进度。",
                    "If loading stalls, you can ask the game to quit normally. Save your progress first if you’re playing.")
            : deckText("请先在游戏内保存再退出。若游戏无响应，可从应用切换器关闭 GLaDiOS，未保存的进度会丢失。",
                    "Save in the game before quitting. If it stops responding, close GLaDiOS in the app switcher. Unsaved progress will be lost."))
        help = paragraphs.joined(separator: "\n\n")
        helping = true
        #endif
    }

    var body: some View {
        let bounds = CGRect(origin: .zero, size: model.area)
        ZStack {
            if model.visible && model.driving && !model.editing && model.tuning == nil && !overlayOwnsInput {
                if !picking && !helping && !confirmQuit {
                    DeckRaceOverlay(sink: model.touch, preferences: racing, layout: model.raceLayout, tuning: racing.tuning)
                }
            } else if model.visible && model.tuning == nil && !overlayOwnsInput {
                BCDTouchLayer(items: model.items, screen: model.area, layoutScale: model.scale,
                              opacity: model.editing ? 1 : 0.74, editing: model.editing,
                              selected: model.selected, input: model.touch, arranging: model)
            } else if !model.visible, model.tuning == nil, !overlayOwnsInput, !DeckMacSession.clientPrompt,
                      !picking, !helping, !confirmQuit, pointer.profile.map.sidebar != nil {
                DeckCRPGControls(preferences: pointer, bounds: bounds, insets: model.insets,
                                 generation: { model.touch.deckInputGeneration }, nudge: model.touch.nudge) { event in
                    model.touch.sendShortcut(event, commandForLabels: model.commandForLabels)
                }
            }
            if let tuning = model.tuning {
                Color.black.opacity(0.55).ignoresSafeArea()
                VStack(spacing: 8) {
                    HStack {
                        Text(tuning == .race ? deckText("赛车方向盘", "Racing Wheel") :
                             tuning == .stick ? deckText("右摇杆", "Right Stick") : deckText("触控方案", "Touch Profiles")).font(.headline)
                        Spacer()
                        Button(deckText("完成", "Done")) { model.tuning = nil }
                            .font(.headline).foregroundStyle(DeckInk.active).frame(minHeight: 44)
                            .accessibilityIdentifier("session.tuning.done")
                    }
                    .padding(.horizontal, 14)
                    if tuning == .race {
                        ScrollView {
                            DeckRaceSettings(prefix: nil, preferences: racing) { model.setVisible(true) }
                        }
                    } else if tuning == .pointer {
                        ScrollViewReader { proxy in
                            ScrollView {
                                DeckPointerSettings(preferences: model.pointer, controller: model.touch.hasController,
                                                    windows: false) {
                                    if model.touch.hasController { model.setVisible(false) }
                                }
                                .environment(\.deckPointerScroll, proxy)
                            }
                        }
                    } else if let stick = model.items.first(where: { $0.action.padName == "RS" }) {
                        ScrollView {
                            DeckStickSettings(diameter: BCDTouchGeometry.diameter(scale: stick.scale, layoutScale: model.scale))
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: 480, maxHeight: 710)
                .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 20))
                .foregroundStyle(.white)
                .padding(.vertical, max(10, max(model.insets.top, model.insets.bottom)))
            } else if model.editing {
                VStack {
                    DeckEditBar(available: model.area.width, hasLayouts: false, showingLayouts: false,
                                changed: model.changed, add: { adding = true }, layouts: {},
                                revert: model.revert, done: model.finish)
                    if model.selected != nil {
                        Button(deckText("移除选中按键", "Remove Selected Button"), role: .destructive, action: model.removeSelected)
                            .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .padding(.top, model.insets.top + 4)
                if adding {
                    DeckMacKeys { action in
                        if let action { model.add(action) }
                        adding = false
                    }
                }
            } else {
                #if !IDECK_MAC_LAB
                if let menu = model.menu {
                    BCDInGameMenu(model: menu, insets: model.insets)
                } else {
                    if !model.movingHUD && (model.showsBar || needsHelp) {
                        playBar(bounds, noticeOnly: !model.showsBar)
                    }
                    BCDHUDHost(feed: model.overlay.hud.feed, viewport: model.area,
                               insets: model.insets, report: { _ in })
                        .accessibilityIdentifier("mac.hud")
                    if model.overlay.showsLog && !model.movingHUD {
                        DeckMacLiveLog(feed: model.overlay.log, area: model.area)
                            .padding(.top, (model.showsBar || needsHelp ? barInsets.top : model.insets.top) + 56)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .allowsHitTesting(false)
                    }
                }
                #else
                playBar(bounds)
                #endif
                if let message = model.quitMessage, !overlayOwnsInput {
                    Text(message)
                        .font(.callout.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 16)
                        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
                        .frame(maxWidth: 490)
                        .padding(.horizontal, max(18, max(model.insets.leading, model.insets.trailing)))
                        .position(x: bounds.midX, y: bounds.height * 0.68)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("mac.quit.declined")
                }
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .onChange(of: racing.enabled) { _, _ in
            model.configureTouch()
            #if !IDECK_MAC_LAB
            model.menu?.changed()
            #endif
        }
        .onChange(of: model.editing || model.tuning != nil || picking || helping || confirmQuit) { _, paused in
            #if IDECK_MAC_LAB
            model.touch.mappingPaused = paused
            #else
            model.auxiliary = paused
            model.syncInput()
            #endif
        }
        .onChange(of: model.serviceNote) { _, _ in acknowledged = nil }
        // This host is a child of the desktop window and does not inherit
        // the Windows session's dark presentation. HUD and log plates are
        // dark even when Settings and the presenting library are light.
        .deckDarkPresentation()
        .environment(\.locale, DeckLanguage.current.locale)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var needsHelp: Bool { model.serviceNote != nil && model.serviceNote != acknowledged }

    // A full-screen iPad guest can hide the status bar and report no top
    // inset. Leave compact windows their existing row above the shoulders.
    private var barInsets: EdgeInsets {
        var edges = model.insets
        if UIDevice.current.userInterfaceIdiom == .pad && model.scale == 1 {
            edges.top = max(edges.top, 32)
        }
        return edges
    }

    private func playBar(_ bounds: CGRect, noticeOnly: Bool = false) -> some View {
        #if IDECK_MAC_LAB
        let escape: (() -> Void)? = nil
        let menu: () -> Void = model.touch.tapEscape
        let layouts: () -> Void = { picking = true }
        #else
        let escape: (() -> Void)? = model.touch.tapEscape
        let menu: () -> Void = { model.overlay.open() }
        let layouts: () -> Void = { model.overlay.open(tab: .controls, page: "layout") }
        #endif
        let obstacles = model.obstacles
        let bar = DeckPlayBar(viewport: model.area, insets: barInsets, visible: model.visible,
                              showsLayouts: true, menuSendsEscape: escape == nil,
                              // A press starting in the center can drift to the
                              // edge of its button before it becomes a bar drag.
                              minimumDragDistance: DeckPlayLayout.button / 2, keepPadTarget: true,
                              quickSwitch: model.offersTouchSwitch,
                              escape: escape, obstacles: obstacles,
                              report: { model.bar = $0 }, keyboard: {
                                  model.touch.pointer.cancel()
                                  model.touch.keyboard?.toggle()
                              },
                              toggleVisible: { model.setVisible(!model.visible) }, layouts: {
                                  model.touch.pointer.cancel()
                                  layouts()
                              },
                              edit: model.edit, menu: menu, help: showHelp,
                              highlightHelp: needsHelp, noticeOnly: noticeOnly)
            .avoidingTouchControls(pointer)
        #if IDECK_MAC_LAB
        return bar
        .alert(deckText("Mac 游戏运行帮助", "Mac Game Help"), isPresented: $helping) {
            if offersQuit {
                Button(deckText("请求退出游戏…", "Request Quit…"), role: .destructive) { confirmQuit = true }
            }
            Button(deckText("知道了", "Got It"), role: .cancel) {}
        } message: { Text(verbatim: help) }
        .alert(deckText("请求退出这款游戏？", "Ask this game to quit?"), isPresented: $confirmQuit) {
            Button(deckText("继续游戏", "Keep Playing"), role: .cancel) {}
            Button(deckText("请求退出", "Request Quit"), role: .destructive) {
                guard model.serviceNote != nil else { return }
                model.touch.target?.requestQuit()
            }
        } message: {
            Text(deckText("未保存的进度可能会丢失。游戏可以取消退出。退出后 GLaDiOS 也可能关闭，重新打开即可回到游戏库。",
                    "Unsaved progress may be lost. The game can cancel the request. GLaDiOS may close when the game quits. Reopen it to return to your library."))
        }
        .confirmationDialog(deckText("选择布局", "Choose Layout"), isPresented: $picking) {
            if racing.available {
                Button(deckText("赛车方向盘", "Racing Wheel")) {
                    model.touch.releaseButtons()
                    model.tuning = .race
                }
            }
            Button(deckText("触控方案", "Touch Profiles")) {
                model.touch.releaseButtons()
                model.tuning = .pointer
            }
            if model.items.contains(where: { $0.action.padName == "RS" }) {
                Button(deckText("右摇杆设置", "Right Stick Settings")) {
                    model.touch.releaseButtons()
                    model.tuning = .stick
                }
            }
            ForEach(DeckLayoutKind.allCases, id: \.self) { kind in
                Button(kind.title) { model.choose(kind) }
            }
        } message: {
            if DeckMacSession.padRoute == .xbox { Text(DeckMacSession.controllerHelp) }
            else { Text(deckText("按游戏保存。横版游戏可试「方向键 + Z / X / C」。完整手柄用左杆发送 WASD，右杆移动光标。隐藏手柄后可直接点按画面。",
                    "Saved per game. Try Arrows + Z / X / C for side-scrollers. Full Controller sends WASD with the left stick and moves the pointer with the right. Hide the controller to touch the screen directly.")) }
        }
        #else
        return bar
        #endif
    }
}

/// Keep the editor over the same game window and away from the guest's
/// input responder, including while choosing keys on a phone in landscape.
private struct DeckMacKeys: View {
    let choose: (BCDTouchAction?) -> Void
    private static let keys: [Int32] = [
        0x1B, 0x0D, 0x09, 0x20, 0x08, 0x10, 0x11, 0x12, 0x25, 0x26, 0x28, 0x27
    ] + Array(0x41...0x5A) + Array(0x30...0x39)

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { choose(nil) }
            VStack(spacing: 10) {
                HStack {
                    Text(deckText("添加按键", "Add Button")).font(.headline)
                    Spacer()
                    Button(deckText("取消", "Cancel")) { choose(nil) }.frame(minHeight: 44)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                        ForEach(Self.keys, id: \.self) { code in
                            key(code == 0x08 ? deckText("退格", "Backspace") : ControlAction.keyLabel(code), .key(code))
                        }
                        key(deckText("鼠标左键", "Left Click"), .mouseLeft)
                        key(deckText("鼠标右键", "Right Click"), .mouseRight)
                        key(deckText("鼠标中键", "Middle Click"), .mouseMiddle)
                        key(deckText("方向摇杆", "Directional Stick"), .keyStick(.arrows))
                        key("WASD", .keyStick(.wasd))
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 554, maxHeight: 560)
            .background(DeckInk.base, in: RoundedRectangle(cornerRadius: 20))
            .foregroundStyle(.white)
            .padding(16)
        }
    }

    private func key(_ name: String, _ action: BCDTouchAction) -> some View {
        Button { choose(action) } label: {
            Text(name).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 44)
                .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}
