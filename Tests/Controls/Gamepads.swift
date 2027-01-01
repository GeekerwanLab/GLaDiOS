// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Offline simulator fixture. Use the production controller observers, player
// settings, GameController callbacks, Mac overlay and Windows C snapshots.
import UIKit
import GameController

// Outlets unrelated to device discovery. No Steam, JIT or Wine process.
struct LogStore { static let shared = Self(); func log(_ message: String) {} }
enum CoverStore { static func stableHash(_ path: String) -> UInt64 { 42 } }
enum BCDDuoFeatures { static let active = false }
enum BCDInputLines { static let players = "players" }
struct BCDInputLive {
    static let shared = Self()
    func write(setting: String, value: String, windowsPath: String) {}
}
struct PadStickMouse { static let shared = Self(); func deckRefresh(_ devices: [GCController]) {} }
struct InputSettings { static let shared = Self(); let sensRel = 1.0 }
enum MetalBackedView { static func toggleKeyboard() {} }
struct HardwareInput {
    static let shared = Self()
    let baseFocused = true
    func stickMoved() {}
    func postRelative(_ dx: Int32, _ dy: Int32) {}
}
private let keyEvents = NSLock()
private var keys = Set<Int32>()
func winios_post_key(_ key: Int32, _ down: Int32) {
    keyEvents.withLock {
        if down == 1 { keys.insert(key) } else { keys.remove(key) }
    }
}
func winios_pointer(_ x: Int32, _ y: Int32, _ flags: UInt32, _ data: UInt32) {}
struct BCDGyroLive {
    static let shared = Self(), active = false, padNeeded = false, stickActive = false
    func padSample(_ state: inout winios_gamepad) {}
}
typealias BCDAimStick = BCDGyroLive
typealias BCDTurboLive = BCDGyroLive
@MainActor final class LibraryModel {
    static let shared = LibraryModel()
    var controllerMode: String?
}

private func xinput(_ index: Int32 = 0) -> winios_gamepad {
    var state = winios_gamepad()
    _ = winios_gamepad_get_state(index, &state)
    return state
}

private func hid() -> winios_hidpad {
    var state = winios_hidpad()
    _ = winios_hidpad_get_state(&state)
    return state
}

private final class MacView: UIView, DeckInputTarget {
    var events = [String]()
    func canRequestQuit() -> Bool { false }
    func requestQuit() {}
    func setControllerActive(_ active: Bool) {}
    func canPoint() -> Bool { true }
    func point(at point: CGPoint) {}
    func touchKey(_ code: UInt16, characters: String, pressed: Bool) { events.append("\(code) \(pressed)") }
    func touchModifier(_ usage: UInt32, pressed: Bool) {}
    func touchButton(_ button: UInt32, pressed: Bool) {}
    func scroll(_ delta: CGPoint) {}
    func move(_ delta: CGPoint) {}
    func touchInsertText(_ text: String) {}
}

@main final class App: UIResponder, UIApplicationDelegate {
    func application(_ app: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Test", sessionRole: session.role)
        config.delegateClass = Scene.self
        return config
    }
}

@MainActor final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let input = GamepadInput.shared
    private let game = GameProfile(windowsPath: "C:\\test.exe")
    private var report = ""
    private struct Failure: Error { let line: UInt }

    private func log(_ value: String) {
        report += "\n" + value
        try! report.write(to: URL.documentsDirectory.appending(path: "report"), atomically: true, encoding: .utf8)
    }

    private func check(_ ok: Bool, line: UInt = #line) throws {
        if !ok { throw Failure(line: line) }
    }

    private func wait(line: UInt = #line, until ready: () -> Bool) async throws {
        for _ in 0..<150 {
            if ready() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw Failure(line: line)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        let w = UIWindow(windowScene: scene as! UIWindowScene)
        w.rootViewController = UIViewController()
        GamepadEventClaim.install(on: w)
        window = w
        w.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard report.isEmpty else { return }
        log("Testing virtual gamepad")
        Task {
            do { try await run(); log("DONE") }
            catch {
                for i: Int32 in 0..<4 {
                    let state = xinput(i)
                    log("XInput \(i) connected=\(state.connected) buttons=\(state.buttons) x=\(state.lx) y=\(state.ly)")
                }
                log("FAIL \(error)")
            }
        }
    }

    private func launch(_ mode: String) {
        game.set(GamepadInput.padModeKey, mode)
        input.beginPadSession()
        input.reserveSessionSlot(touchControls: false)
    }

    private func testPictureHost() throws {
        guard let game = window, let scene = game.windowScene,
              let root = game.rootViewController?.view else { throw Failure(line: #line) }
        let input = UIView(frame: root.bounds)
        root.addSubview(input)
        let host = UIView(frame: game.bounds), desktop = UIView(frame: game.bounds)
        host.isUserInteractionEnabled = false
        desktop.isUserInteractionEnabled = false
        let overlay = UIWindow(windowScene: scene), display = UIWindow(windowScene: scene)
        let keyboard = UIWindow(windowScene: scene)
        keyboard.rootViewController = UIViewController()
        keyboard.windowLevel = .normal + 102
        overlay.rootViewController = UIViewController()
        overlay.windowLevel = .normal + 101
        display.rootViewController = UIViewController()
        defer {
            test_compositor(nil)
            DeckPictureHost.place(host, in: nil, above: nil)
            input.removeFromSuperview()
            keyboard.isHidden = true
            overlay.isHidden = true
            display.isHidden = true
            game.makeKeyAndVisible()
        }
        func inOrder() -> Bool {
            guard let picture = game.subviews.firstIndex(of: host),
                  let surface = game.subviews.firstIndex(of: desktop) else { return false }
            let point = CGPoint(x: game.bounds.midX, y: game.bounds.midY)
            return picture < surface && game.hitTest(point, with: nil) === input
        }

        // Without a binding, a temporary key window takes the desktop.
        overlay.makeKeyAndVisible()
        test_compositor(desktop)
        try check(desktop.superview === overlay)
        DeckPictureHost.place(host, in: game, above: input)
        try check(overlay.isKeyWindow && inOrder())
        test_compositor(nil)
        test_compositor(desktop)
        DeckPictureHost.place(host, in: game, above: input)
        try check(inOrder())

        // A TV handoff must return to the game even with the keyboard up.
        keyboard.makeKeyAndVisible()
        DeckPictureHost.place(host, in: display, above: input)
        try check(host.superview === display && desktop.superview === display)
        DeckPictureHost.place(host, in: game, above: input)
        try check(keyboard.isKeyWindow && inOrder())

        // The desktop can already be in the right window before Metal.
        game.makeKeyAndVisible()
        DeckPictureHost.place(host, in: nil, above: nil)
        try check(host.superview == nil && desktop.superview === game)
        DeckPictureHost.place(host, in: game, above: input)
        try check(inOrder())
        log("PASS controls and keyboard focus, display handoff and early desktop ordering")
    }

    private func run() async throws {
        try testPictureHost()
        let config = GCVirtualController.Configuration()
        config.isHidden = true
        config.elements = [GCInputButtonA, GCInputButtonB, GCInputLeftThumbstick, GCInputRightTrigger]
        let virtual = GCVirtualController(configuration: config)
        try await virtual.connect()
        try await wait { virtual.controller?.extendedGamepad != nil && GCController.controllers().contains { $0 === virtual.controller } }
        let players = BCDPlayersLive.keys(for: GCController.controllers())
        guard let device = virtual.controller, let initial = device.extendedGamepad,
              let key = players[ObjectIdentifier(device)], let url = game.url else { throw Failure(line: #line) }
        // Simulator may already supply a silent MFi pad ahead of ours.
        BCDInputPrefs.shared.set(BCDInputLines.players, game: "", line: "p1-pad", value: key)
        setenv("MADEIRA_CFG_GAME", url.path, 1)
        let library = LibraryController.shared
        library.configure(enabled: true, ownsInput: false)
        BCDControllerHub.shared.start(.inert)
        virtual.setValue(1, forButtonElement: GCInputButtonA)
        virtual.setPosition(CGPoint(x: 0.75, y: -1), forDirectionPadElement: GCInputLeftThumbstick)
        try await wait { initial.buttonA.isPressed && initial.leftThumbstick.yAxis.value < -0.99 }
        launch("xinput")
        try check(xinput().connected == 1 && xinput().buttons == 0x1000 && xinput().lx > 24000 && xinput().ly < -32000)
        input.start() // A second on-appear must not attach handlers twice.
        log("PASS preconnected pad, saved player 1, first XInput scan and axes")

        // The library may have already attached devices before it learns
        // which one owns player 1. Reconcile on launch even with the same list.
        func assign(_ slot: Int) {
            for i in 1...2 {
                BCDInputPrefs.shared.set(BCDInputLines.players, game: "", line: "p\(i)-pad", value: i == slot ? key : "")
            }
            BCDPlayersLive.shared.reload()
        }
        assign(2)
        launch("xinput")
        try check(xinput(1).buttons == 0x1000 && xinput().buttons == 0)
        assign(1)
        launch("xinput")
        try check(xinput().buttons == 0x1000 && xinput(1).buttons == 0)
        log("PASS saved player changes applied before launch")

        let owner = UUID(), control = UUID()
        input.configureTouch(controls: [control])
        input.touch(owner: owner, control: control, value: TouchPadAction.sample("B"))
        try await wait { xinput().buttons == 0x3000 }
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try await wait { xinput().connected == 1 && xinput().buttons == 0 && xinput().ly == 0 }
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait { xinput().buttons == 0x1000 }
        input.configureTouch(controls: [])
        log("PASS simultaneous touch and controller, inactive neutral and resume")

        library.configure(enabled: true, ownsInput: true)
        try await wait { xinput().connected == 1 && xinput().buttons == 0 && xinput().ly == 0 }
        library.configure(enabled: true, ownsInput: false)
        try await wait { xinput().buttons == 0x1000 }
        input.setKeyboardMouse(.template)
        try await wait { xinput().connected == 0 && keyEvents.withLock { keys.contains(0x20) } }
        library.configure(enabled: true, ownsInput: true)
        try await wait { keyEvents.withLock { keys.isEmpty } }
        input.reserveSessionSlot(touchControls: false)
        try check(xinput().connected == 0)
        library.configure(enabled: true, ownsInput: false)
        try await wait { keyEvents.withLock { keys.contains(0x20) } }
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        input.reserveSessionSlot(touchControls: false)
        try check(xinput().connected == 0 && keyEvents.withLock { keys.isEmpty })
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        input.configureTouch(controls: [control])
        input.touch(owner: owner, control: control, value: TouchPadAction.sample("B"))
        try await wait { xinput().buttons == 0x2000 && keyEvents.withLock { keys.contains(0x20) } }
        input.configureTouch(controls: [])
        input.setKeyboardMouse(nil)
        try await wait { xinput().buttons == 0x1000 && keyEvents.withLock { keys.isEmpty } }
        log("PASS menu ownership, keyboard mapping, release and resume")

        _ = MadeiraConfig.set("env.MADEIRA_HIDPAD_XINPUT", "1")
        game.set("env.MADEIRA_HIDPAD_XINPUT", "0")
        launch("hid")
        try check(GamepadInput.sessionHIDKind == "generic" && xinput().connected == 0 && hid().buttons == 0x1000)
        virtual.setValue(0.75, forButtonElement: GCInputRightTrigger)
        try await wait { hid().right_trigger > 180 && hid().buttons & WINIOS_HIDPAD_R2 != 0 }
        launch("xbox360")
        try check(xinput().buttons == 0x1000 && hid().connected == 1)
        log("PASS per-game HID-only, analog trigger, Xbox dual API")
        virtual.disconnect()
        try await wait { xinput().connected == 0 && hid().connected == 0 }
        update("deckEarlyPad", game, true)
        launch("xinput")
        try check(xinput().connected == 1 && xinput().buttons == 0)
        LibraryModel.shared.controllerMode = "keys"
        launch("xinput")
        try check(xinput().connected == 0)
        LibraryModel.shared.controllerMode = nil
        _ = MadeiraConfig.set("env.MADEIRA_PAD_EARLY_SLOT", "1")
        update("deckEarlyPad", game, false)
        launch("xinput")
        try check(xinput().connected == 0)
        update("deckEarlyPad", game, true)
        try check(game.get("env.MADEIRA_PAD_EARLY_SLOT") == nil)
        launch("xinput")
        try check(xinput().connected == 1)
        update("deckEarlyPad", game, false)
        launch("xinput")
        try check(xinput().connected == 0)
        log("PASS disconnect, reservation round trip, keyboard mode and opt-out")

        launch("xbox360")
        input.configureTouch(controls: [control])
        var wheel = DeckRaceWheel()
        let t = DeckRaceTuning(mode: .easy)
        var contacts = DeckRaceContacts<Int>()
        func race(_ axis: Double, stick: Bool = false) {
            let frame = contacts.frame(mode: .easy, steering: axis)
            input.touch(owner: owner, control: control, value: frame.gamepad(stickPedals: stick))
        }
        for i in 0...60 {
            let angle = Double(i) * .pi / 180
            race(wheel.update(.init(time: Double(i) / 100, gravityX: cos(angle), gravityY: sin(angle),
                                    rotationZ: -.pi / 1.8), tuning: t))
        }
        try await wait { xinput().lx == 32767 && xinput().right_trigger == 255 && hid().lx == 32767 && hid().right_trigger == 255 }
        contacts.begin(1, key: .brake, at: .zero)
        race(-0.5)
        try await wait { xinput().lx == -16384 && xinput().right_trigger == 0 && xinput().left_trigger == 255 &&
            hid().right_trigger == 0 && hid().left_trigger == 255 }
        race(0, stick: true)
        try await wait { xinput().ry == -32768 && hid().ry == -32768 && xinput().left_trigger == 0 }
        contacts.end(1)
        race(0, stick: true)
        try await wait { xinput().ry == 32767 && hid().ry == 32767 }
        input.configureTouch(controls: [control], acceptingInput: false)
        race(1)
        try await wait { xinput().lx == 0 && xinput().ry == 0 && xinput().right_trigger == 0 && hid().right_trigger == 0 }
        input.configureTouch(controls: [])
        try await wait { xinput().connected == 0 && hid().connected == 0 }
        log("PASS racing through XInput and HID, brake priority, pedal mappings and menu release")

        // No reservation and no physical device. Exercise the real publisher
        // with one Windows controller exposed through both APIs.
        launch("xbox360")
        input.configureTouch(controls: [], keepConnected: true)
        input.reserveSessionSlot(touchControls: false)
        try check(xinput().connected == 0 && hid().connected == 0)
        input.configureTouch(controls: [control])
        input.touch(owner: owner, control: control, value: TouchPadAction.sample("B"))
        try await wait { xinput().buttons == 0x2000 && hid().buttons != 0 }
        input.configureTouch(controls: [], keepConnected: true)
        // A late event from the previous owner must not revive the press.
        input.touch(owner: owner, control: control, value: TouchPadAction.sample("A"))
        input.reserveSessionSlot(touchControls: false)
        try check(xinput().connected == 1 && hid().connected == 1)
        try check(xinput().buttons == 0 && hid().buttons == 0)
        input.configureTouch(controls: [control], acceptingInput: false)
        input.configureTouch(controls: [control])
        input.touch(owner: owner, control: control, value: TouchPadAction.sample("A"))
        try await wait { xinput().buttons == 0x1000 && hid().buttons != 0 }
        input.configureTouch(controls: [])
        try await wait { xinput().connected == 0 && hid().connected == 0 }
        launch("xinput")
        log("PASS controller handoff, no new slot, neutral XInput and HID, late input rejected")

        for _ in 0..<3 {
            try await virtual.connect()
            virtual.setValue(1, forButtonElement: GCInputButtonA)
            try await wait { xinput().buttons == 0x1000 }
            virtual.disconnect()
            try await wait { xinput().connected == 0 }
        }
        try await virtual.connect()
        virtual.setPosition(.zero, forDirectionPadElement: GCInputLeftThumbstick)
        virtual.setValue(0, forButtonElement: GCInputRightTrigger)
        virtual.setValue(1, forButtonElement: GCInputButtonA)
        try await wait { xinput().buttons == 0x1000 && xinput().ly == 0 && xinput().right_trigger == 0 }
        guard let connected = virtual.controller, let profile = connected.extendedGamepad,
              let scene = window?.windowScene else { throw Failure(line: #line) }
        input.beginMacSession()
        try check(!BCDControllerHub.shared.isOn && xinput().connected == 0)
        try check(profile.valueChangedHandler == nil && profile.buttonA.pressedChangedHandler == nil)
        let guest = UIWindow(windowScene: scene)
        let root = UIViewController()
        guest.rootViewController = root
        let view = MacView(frame: root.view.bounds)
        root.view.addSubview(view)
        guest.makeKeyAndVisible()
        update("deckMacPadKeys", game, false, "native")
        try check(String(cString: DeckMacAdapters(DeckMacSession.self, 1145350)) == "")
        DeckMacSession.attach(to: root, input: view)
        try check(guest.interactions.contains { $0 is GCEventInteraction })
        var guestPressed = false
        profile.buttonA.pressedChangedHandler = { _, _, down in
            precondition(Thread.isMainThread)
            guestPressed = down
        }
        NotificationCenter.default.post(name: .GCControllerDidConnect, object: connected)
        virtual.setValue(0, forButtonElement: GCInputButtonA)
        try await wait { !profile.buttonA.isPressed }
        virtual.setValue(1, forButtonElement: GCInputButtonA)
        try await wait { guestPressed }
        try check(view.events.isEmpty && profile.valueChangedHandler == nil)
        profile.buttonA.pressedChangedHandler = nil
        log("PASS reconnect, native Mac callback ownership and no duplicate keys")

        update("deckMacSpatial", game, true)
        try check(DeckMacFX.enabled(for: 1145350) && !DeckMacFX.enabled(for: 1086940))
        update("deckMacPadKeys", game, true)
        try check(DeckMacFX.enabled(for: 1145350))
        update("deckMacSpatial", game, false)
        try check(!DeckMacFX.enabled(for: 1145350))
        try check(String(cString: DeckMacAdapters(DeckMacSession.self, 1145350)) == "GameController")
        DeckMacSession.attach(to: root, input: view)
        root.view.layoutIfNeeded()
        try await wait { view.events == ["36 true"] }
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        try check(view.events == ["36 true", "36 false"])
        view.events.removeAll()
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try await wait { view.events == ["36 true"] }
        virtual.disconnect()
        try await wait { view.events == ["36 true", "36 false"] }
        NotificationCenter.default.post(name: Notification.Name("GLaDiOSMacWindowWillClose"), object: guest)
        guest.isHidden = true
        // A system controller connected after 2077 opened its window
        // drives the same guest profile, including with touch controls hidden.
        UserDefaults.standard.set(false, forKey: "GLaDiOS.mac.pad.v1.1091500.visible")
        let xboxWindow = UIWindow(windowScene: scene)
        let host = UIViewController()
        xboxWindow.rootViewController = host
        let inputView = MacView(frame: host.view.bounds)
        host.view.addSubview(inputView)
        xboxWindow.makeKeyAndVisible()
        try check(String(cString: DeckMacAdapters(DeckMacSession.self, 1091500)) == "GameController:MetalFX")
        DeckMacSession.attach(to: host, input: inputView)
        host.view.layoutIfNeeded()
        guard let xbox = DeckMacGamepad.guestProfile else { throw Failure(line: #line) }
        var edges = [Bool]()
        var buttonEvents = 0
        xbox.valueChangedHandler = { pad, element in
            if element === pad.buttonB { buttonEvents += 1 }
        }
        xbox.buttonB.valueChangedHandler = { _, _, down in
            precondition(Thread.isMainThread)
            edges.append(down)
        }
        try await virtual.connect()
        virtual.setValue(1, forButtonElement: GCInputButtonB)
        virtual.setPosition(CGPoint(x: 0.36, y: -0.41), forDirectionPadElement: GCInputLeftThumbstick)
        virtual.setValue(0.52, forButtonElement: GCInputRightTrigger)
        try await wait {
            edges == [true] && buttonEvents == 1 && xbox.buttonB.isPressed && abs(xbox.leftThumbstick.xAxis.value - 0.36) < 0.01 &&
                abs(xbox.leftThumbstick.yAxis.value + 0.41) < 0.01 && abs(xbox.rightTrigger.value - 0.52) < 0.01
        }
        try check(virtual.controller?.extendedGamepad !== xbox && inputView.events.isEmpty)
        try check(virtual.controller?.extendedGamepad?.valueChangedHandler == nil)
        virtual.disconnect()
        try await wait { edges == [true, false] && buttonEvents == 2 && GamepadSample.physical(xbox) == GamepadSample() }
        xbox.valueChangedHandler = nil
        xbox.buttonB.valueChangedHandler = nil
        try await virtual.connect()
        virtual.setValue(1, forButtonElement: GCInputButtonA)
        try await wait { xbox.buttonA.isPressed }
        try check(DeckMacGamepad.guestProfile === xbox && inputView.events.isEmpty && xinput().connected == 0)
        virtual.disconnect()
        try await wait { !xbox.buttonA.isPressed }
        // Some games leave their window visible on return. Only the
        // attached guest windows should retire, even with a button held.
        try await virtual.connect()
        virtual.setValue(1, forButtonElement: GCInputButtonA)
        try await wait { xbox.buttonA.isPressed }
        DeckMacSession.gameReturned(in: scene)
        try check(xboxWindow.isHidden && window?.isHidden == false && DeckMacGamepad.guestProfile == nil)
        virtual.disconnect()
        try await Task.sleep(nanoseconds: 100_000_000)
        try check(inputView.events.isEmpty && xbox.buttonA.isPressed)
        log("PASS Mac Xbox gamepad hot-plug, analog input, hidden controls, disconnect, reconnect and exit")

        update("deckMacPadKeys", game, false)
        try check(String(cString: DeckMacAdapters(DeckMacSession.self, 1145350)) == "GameController")
        try check(DeckMacSession.padRoute == .xbox && DeckMacGamepad.guestProfile != nil)
        DeckMacSession.gameReturned(in: scene)
        try check(DeckMacGamepad.guestProfile == nil)
        input.endMacSession()
        try check(BCDControllerHub.shared.isOn)
        log("PASS Mac desktop mapping, release on disconnect and library return")
    }
}
