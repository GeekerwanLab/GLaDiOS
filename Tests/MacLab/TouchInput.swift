// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import GameController

// In-process responder tests only. Never post events to the system or a game.
@MainActor private final class TestWindow: UIWindow {
    var receivesInput = true
    override var isKeyWindow: Bool { receivesInput }
}

private final class InputFinger: UITouch {
    var point = CGPoint(x: 20, y: 60)
    var time = ProcessInfo.processInfo.systemUptime
    override var timestamp: TimeInterval { time }
    override var type: UITouch.TouchType { .direct }
    override func location(in view: UIView?) -> CGPoint { point }
}

@MainActor private final class InputProbe: UIView, DeckInputTarget {
    let testWindow = TestWindow(frame: .zero)
    override var window: UIWindow? { testWindow }
    var events = [String]()
    var onKeyDown: (() -> Void)?
    var onPoint: (() -> Void)?
    private(set) var controllerActive = false
    private(set) var mousePauses = [Bool]()
    func setMousePaused(_ paused: Bool) { mousePauses.append(paused) }
    func canRequestQuit() -> Bool { false }
    func requestQuit() { preconditionFailure("unexpected quit") }
    func setControllerActive(_ active: Bool) { controllerActive = active }
    var allowsPointer = true
    func canPoint() -> Bool { allowsPointer && !controllerActive && testWindow.receivesInput }
    func point(at p: CGPoint) {
        events.append("point \(Int(p.x)) \(Int(p.y))")
        onPoint?()
    }
    func touchKey(_ code: UInt16, characters: String, pressed: Bool) {
        events.append("key \(code) \(pressed)")
        if pressed { onKeyDown?() }
    }
    func touchModifier(_ usage: UInt32, pressed: Bool) { events.append("mod \(usage) \(pressed)") }
    func touchButton(_ button: UInt32, pressed: Bool) { events.append("mouse \(button) \(pressed)") }
    func scroll(_ delta: CGPoint) { events.append("scroll \(Int(delta.y))") }
    func move(_ delta: CGPoint) { events.append("move") }
    func touchInsertText(_ text: String) { events.append("text \(text)") }
    func expect(_ expected: [String]) {
        precondition(events == expected, "expected \(expected) but received \(events)")
        events.removeAll()
    }
}

@main enum TouchInputCheck {
    @MainActor private static func externalPad() {
        func adapters(_ game: UInt32) -> String {
            String(cString: DeckMacAdapters(DeckMacSession.self, game))
        }
        for mapped in [false, true] {
            for game: UInt32 in [870780, 1086940, 1145350, 1332010, 1601580, 275850, 1868140, 3117820, 424242] {
                let names = String(cString: DeckMacAdapterNames(game, mapped))
                precondition(names == (mapped ? "GameController" : ""))
            }
            let isolated = String(cString: DeckMacAdapterNames(1091500, mapped))
            precondition(isolated == (mapped ? "GameController:MetalFX" : "MetalFX"))
        }
        precondition(adapters(870780) == "GameController" && DeckMacSession.padRoute == .xbox)
        xboxPad()
        DeckMacPad.setRoute(.keyboard, for: 870780)
        precondition(adapters(870780) == "GameController" && DeckMacSession.padRoute == .keyboard)
        precondition(DeckMacGamepad.guestProfile == nil && DeckMacSession.xbox == nil)
        DeckMacPad.setRoute(.xbox, for: 870780)
        precondition(adapters(1091500) == "GameController:MetalFX" && DeckMacSession.padRoute == .xbox)
        xboxPad()
        DeckMacPad.setRoute(.keyboard, for: 1091500)
        precondition(adapters(1091500) == "GameController:MetalFX" && DeckMacSession.padRoute == .keyboard)
        precondition(DeckMacGamepad.guestProfile == nil && DeckMacSession.xbox == nil)
        precondition(DeckMacSession.controllerHelp.contains("WASD"))
        DeckMacPad.setRoute(.xbox, for: 1091500)
        for game: UInt32 in [1086940, 1145350, 1332010, 1601580, 275850, 1868140, 3117820, 424242] {
            precondition(adapters(game) == "GameController" && DeckMacSession.padRoute == .xbox)
            precondition(DeckMacGamepad.guestProfile != nil)
        }
        DeckMacPad.setRoute(.native, for: 1086940)
        precondition(adapters(1086940) == "" && DeckMacSession.padRoute == .native)
        precondition(DeckMacGamepad.guestProfile == nil)
        DeckMacPad.setRoute(.xbox, for: 1086940)

        let probe = InputProbe()
        let input = DeckTouch()
        input.target = probe
        let device = GCController.withExtendedGamepad()
        let pad = device.extendedGamepad!
        pad.buttonA.setValue(1)
        input.configure([])
        input.follow(pad)
        input.follow(pad)
        input.configure([])
        input.follow(nil)
        probe.expect(["key 36 true", "key 36 false"])

        pad.buttonA.setValue(0)
        pad.leftThumbstick.setValueForXAxis(0, yAxis: 1)
        input.follow(pad)
        input.follow(nil)
        probe.expect(["key 13 true", "key 13 false"])
        pad.leftThumbstick.setValueForXAxis(0, yAxis: 0)
        pad.rightTrigger.setValue(0.03)
        input.follow(pad)
        input.follow(nil)
        probe.expect([])
        pad.rightTrigger.setValue(1)
        input.follow(pad)
        // Replacing a gesture with the virtual controller must not
        // release an identical button held by the physical trigger.
        input.sendPointer(.button(0, down: true, at: .zero), from: probe)
        input.configure([])
        probe.expect(["mouse 0 true", "point 0 0"])
        input.follow(nil)
        probe.expect(["mouse 0 false"])
        input.follow(pad)
        input.send(.mouse(BCDTouchEvent.leftDown))
        input.follow(nil)
        probe.expect(["mouse 0 true"])
        input.send(.mouse(BCDTouchEvent.leftUp))
        probe.expect(["mouse 0 false"])
        let finger = InputFinger()
        input.direct([finger], phase: .began, in: probe, map: .preset(.rts))
        input.mappingPaused = true
        precondition(!input.pointer.active)
        input.direct([finger], phase: .began, in: probe, map: .preset(.rts))
        precondition(!input.pointer.active)
        input.follow(pad)
        input.follow(nil)
        probe.expect([])
        input.mappingPaused = false
        input.direct([finger], phase: .ended, in: probe, map: .preset(.rts))
        probe.expect([])
        input.follow(pad)
        input.discardButtons()
        input.releaseButtons()
        probe.expect(["mouse 0 true"])

        pad.rightTrigger.setValue(0)
        pad.leftThumbstick.setValueForXAxis(0.3, yAxis: 0)
        let stick = BCDTouchItem(id: UUID(), x: 0.5, y: 0.3, scale: 1, action: .pad("LS"), padLink: nil)
        input.configure([stick])
        input.follow(pad)
        precondition(probe.mousePauses == [true, false])
        input.touch(owner: UUID(), control: stick.id, value: TouchPadAction.sample("LS", x: 1))
        input.interrupt()
        probe.expect(["key 2 true", "key 2 false"])

        pad.rightThumbstick.setValueForXAxis(1, yAxis: 0)
        input.servicePrompt(true)
        input.follow(pad)
        input.configure([stick])
        precondition(!input.acceptsPromptTap)
        input.follow(nil)
        precondition(input.acceptsPromptTap)
        pad.buttonA.setValue(1)
        pad.buttonB.setValue(1)
        probe.onKeyDown = { input.discardButtons() }
        input.follow(pad)
        input.releaseButtons()
        precondition(probe.events.count == 1 && probe.events[0].hasSuffix(" true"))
        print("PASS Mac adapter selection, external pad, stick and trigger, shared holds, pause and teardown")
    }

    @MainActor private static func xboxPad() {
        let probe = InputProbe(), input = DeckTouch()
        input.target = probe
        input.gamepad = DeckMacSession.xbox
        var firstPresses = 0
        input.gamepad?.firstPress = { firstPresses += 1 }
        // The host can already publish frames before the guest asks for a
        // controller. Neither those buttons nor analog noise count as play.
        // GameController can enqueue profile notifications. Keep this
        // separate from the A-button callback sequence below.
        input.gamepad?.update(TouchPadAction.sample("B"), from: input)
        input.gamepad?.update(GamepadSample(), from: input)
        precondition(firstPresses == 0)
        let pad = DeckMacGamepad.guestProfile!
        input.gamepad?.update(GamepadSample(lx: 9000), from: input)
        input.gamepad?.update(GamepadSample(), from: input)
        precondition(firstPresses == 0)
        precondition(pad.controller?.isSnapshot == true)
        precondition(!GCController.controllers().contains { $0.extendedGamepad === pad })
        precondition(DeckMacSession.controllerHelp.contains("Xbox"))
        let item = BCDTouchItem(id: UUID(), x: 0.5, y: 0.3, scale: 1, action: .pad("A"), padLink: nil)
        let owner = UUID()
        input.configure([item])
        func touch(_ sample: GamepadSample?) {
            input.touch(owner: owner, control: item.id, value: sample)
        }
        // The guest observes native button callbacks and continuous axes.
        // Do not let keyboard, pointer or a second device leak into the game.
        var edges = [Bool]()
        var buttonEvents = 0
        pad.valueChangedHandler = { profile, element in
            if element === profile.buttonA { buttonEvents += 1 }
        }
        pad.buttonA.valueChangedHandler = { _, _, down in edges.append(down) }
        for (name, mask) in TouchPadAction.buttons {
            touch(TouchPadAction.sample(name))
            precondition(GamepadSample.physical(pad).buttons == mask, name)
            touch(nil)
        }
        let full = GamepadSample(buttons: 0x5389, lt: 28, rt: 191, lx: -32768, ly: 6500, rx: 32767, ry: -1337)
        touch(full)
        precondition(GamepadSample.physical(pad) == full)
        input.configure([item])
        precondition(GamepadSample.physical(pad) == GamepadSample())
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(edges == [true, false, true, false])
        precondition(firstPresses == 1)
        precondition(buttonEvents == edges.count, "Missing profile callbacks: \(buttonEvents)/\(edges.count)")
        pad.valueChangedHandler = nil
        pad.buttonA.valueChangedHandler = nil

        input.configure([], wheel: item.id)
        precondition(input.hasController)
        let automatic = DeckRaceFrame(steering: -0.5, throttle: 1)
        touch(automatic.gamepad(stickPedals: false))
        precondition(GamepadSample.physical(pad) == GamepadSample(rt: 255, lx: -16384))
        touch(DeckRaceFrame(steering: 1, brake: 0.5).gamepad(stickPedals: false))
        precondition(GamepadSample.physical(pad) == GamepadSample(lt: 128, lx: 32767))
        touch(automatic.gamepad(stickPedals: true))
        precondition(GamepadSample.physical(pad) == GamepadSample(lx: -16384, ry: 32767))
        input.configure([])
        precondition(!input.hasController && GamepadSample.physical(pad) == GamepadSample())
        input.configure([item])
        print("PASS Mac racing wheel, analog pedals, right stick mapping and hide")

        let device = GCController.withExtendedGamepad()
        let external = device.extendedGamepad!
        external.buttonA.setValue(1)
        external.leftThumbstick.setValueForXAxis(0.16, yAxis: -0.08)
        external.rightThumbstick.setValueForXAxis(-0.7, yAxis: 0.4)
        external.leftTrigger.setValue(0.07)
        input.follow(external)
        let hardware = GamepadSample.physical(external)
        precondition(hardware == GamepadSample.physical(pad))
        touch(full)
        precondition(GamepadSample.physical(pad) == .merge(physical: hardware, touch: full))
        // Holding A across a layout or visibility change must not release it.
        input.configure([])
        precondition(GamepadSample.physical(pad) == hardware && pad.buttonA.isPressed)
        input.mappingPaused = true
        precondition(GamepadSample.physical(pad) == GamepadSample())
        input.mappingPaused = false
        precondition(GamepadSample.physical(pad) == GamepadSample())
        external.buttonA.setValue(0)
        external.rightThumbstick.setValueForXAxis(0, yAxis: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        external.buttonX.setValue(1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        precondition(pad.buttonX.isPressed && !pad.buttonA.isPressed)
        input.follow(nil)
        precondition(GamepadSample.physical(pad) == GamepadSample())

        input.configure([item])
        touch(full)
        let other = InputProbe(), inactive = DeckTouch()
        other.testWindow.receivesInput = false
        inactive.target = other
        inactive.gamepad = input.gamepad
        inactive.configure([])
        inactive.interrupt()
        precondition(GamepadSample.physical(pad) == full)
        probe.testWindow.receivesInput = false
        input.interrupt()
        precondition(GamepadSample.physical(pad) == GamepadSample())
        touch(full)
        precondition(GamepadSample.physical(pad) == GamepadSample())
        probe.expect([])
        probe.testWindow.receivesInput = true
        input.send(.key(0x46, down: true))
        input.releaseButtons()
        probe.expect(["key 3 true", "key 3 false"])
        // A delayed touch cancellation cannot re-enter a retired game.
        touch(full)
        _ = DeckMacGamepad.prepare(enabled: false)
        touch(nil)
        precondition(GamepadSample.physical(pad) == full && DeckMacGamepad.guestProfile == nil)
        // Verify HID observer, readHIDState, markHIDRequested firstPress, and claimGameController handoff.
        var hidEvents: [(Bool, UInt16, Int16, Int16)] = []
        DeckMacGamepad.setHIDObserver { connected, buttons, lx, ly, _, _, _, _ in
            hidEvents.append((connected, buttons, lx, ly))
        }
        defer { DeckMacGamepad.setHIDObserver(nil) }
        let hidInput = DeckTouch()
        hidInput.target = probe
        probe.testWindow.receivesInput = true
        let hidPad = DeckMacGamepad.prepare(enabled: true)!
        hidInput.gamepad = hidPad
        var hidFirst = 0
        hidPad.firstPress = { hidFirst += 1 }
        precondition(DeckMacGamepad.hidConnected)
        DeckMacGamepad.markHIDRequested()
        hidPad.update(GamepadSample(buttons: 0x1000, lx: 500, ly: -600), from: hidInput)
        precondition(hidFirst == 1)
        var readOk = false
        DeckMacGamepad.readHIDState { connected, buttons, lx, ly, _, _, _, _ in
            readOk = connected && buttons == 0x1000 && lx == 500 && ly == -600
        }
        precondition(readOk && hidEvents.contains { $0.0 && $0.1 == 0x1000 && $0.2 == 500 && $0.3 == -600 })
        DeckMacGamepad.claimGameController()
        precondition(!DeckMacGamepad.hidConnected)
        precondition(hidEvents.last?.0 == false)
        _ = DeckMacGamepad.prepare(enabled: false)
        precondition(!DeckMacGamepad.hidConnected)
        print("PASS Mac Xbox profile, button and profile callbacks, analog input, shared holds, menu, focus and teardown")
    }

    @MainActor private static func pointerTakeover() {
        let probe = InputProbe(), finger = InputFinger(), input = DeckTouch()
        input.target = probe
        var map = DeckPointerMap.preset(.rts)
        func send(_ phase: UITouch.Phase) {
            input.direct([finger], phase: phase, in: probe, map: map)
        }
        send(.began)
        probe.allowsPointer = false
        send(.ended)
        precondition(!input.pointer.active)
        probe.expect([])

        // Make the timer due on the next run-loop turn. A modal can take
        // over without UIKit sending a move or ending the original touch.
        probe.allowsPointer = true
        finger.time = ProcessInfo.processInfo.systemUptime - 1
        send(.began)
        precondition(input.pointer.active)
        probe.allowsPointer = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(!input.pointer.active)
        probe.allowsPointer = true
        send(.ended)
        probe.expect([])

        // An already started drag still needs its mouse-up and Shift-up.
        map[.drag] = .shiftLeft
        finger.time = ProcessInfo.processInfo.systemUptime
        send(.began)
        finger.point.x += 40
        send(.moved)
        probe.allowsPointer = false
        send(.moved)
        send(.ended)
        probe.expect(["mod 225 true", "point 20 60", "mouse 0 true", "point 60 60",
                      "mouse 0 false", "mod 225 false"])

        // A switch interrupts the tap pulse before the scheduled key-up.
        probe.allowsPointer = true
        map.bind(.tap, to: .init(key: 0x31, modifier: .control))
        send(.began)
        send(.ended)
        input.configure([])
        probe.expect(["mod 224 true", "key 18 true", "key 18 false", "mod 224 false"])

        // A contact can highlight a target before it becomes either a
        // click or a drag. A second finger or a takeover retires the cue.
        map = .preset(.crpg)
        func rings() -> Int { probe.layer.sublayers?.filter { $0 is CAShapeLayer }.count ?? 0 }
        finger.time = ProcessInfo.processInfo.systemUptime
        send(.began)
        probe.expect(["point 60 60"])
        precondition(rings() == 1)
        let second = InputFinger()
        input.direct([second], phase: .began, in: probe, map: map)
        precondition(rings() == 0)
        input.interrupt()
        probe.expect([])
        send(.began)
        precondition(rings() == 1)
        input.interrupt()
        precondition(rings() == 0)
        probe.expect(["point 60 60"])

        // The drag can already be over the far slot when the game samples
        // the pickup. With no more moves the timer must still catch up.
        for pause in [false, true] {
            finger.point.x = 60
            finger.time = ProcessInfo.processInfo.systemUptime - 0.5
            send(.began)
            finger.point.x = 395
            finger.time = ProcessInfo.processInfo.systemUptime
            send(.moved)
            probe.expect(["point 60 60", "point 60 60", "point 60 60", "mouse 0 true"])
            if pause { probe.onPoint = { probe.allowsPointer = false } }
            let limit = Date().addingTimeInterval(1)
            while probe.events.count < 2, Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            probe.onPoint = nil
            if pause {
                precondition(!input.pointer.active)
                probe.allowsPointer = true
                probe.expect(["point 65 60", "mouse 0 false"])
            } else {
                probe.expect(["point 65 60", "point 395 60"])
                send(.ended)
                probe.expect(["mouse 0 false"])
            }
        }

        // Relative aiming cannot escape into a modal or an inactive window.
        input.nudge(CGPoint(x: -3, y: 6))
        probe.allowsPointer = false
        input.nudge(CGPoint(x: 5, y: 0))
        probe.allowsPointer = true
        probe.testWindow.receivesInput = false
        input.nudge(CGPoint(x: 4, y: 4))
        probe.testWindow.receivesInput = true
        probe.expect(["move"])

        // Teardown during the initial hover cancels the rest of the event.
        probe.onPoint = { input.discardButtons() }
        input.sendPointer(.button(0, down: true, at: .zero), from: probe)
        input.sendPointer(.wheel(1, at: .zero), from: probe)
        input.releaseButtons()
        probe.expect(["point 0 0", "point 0 0"])
    }

    @MainActor private static func preferences() {
        let name = "org.gladios.probe." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let p = DeckStickPreferences(defaults: defaults)
        p.select("win.100")
        p.update(DeckStickTuning(mode: .swipe, sensitivity: 120, invertY: true))
        p.select("win.200")
        precondition(p.value == DeckStickTuning())
        p.update(DeckStickTuning(precision: 80))
        p.select("mac.100", pointer: true)
        precondition(p.pointer && p.value == DeckStickTuning())
        p.select("win.100")
        precondition(!p.pointer && p.value.mode == .swipe && p.value.sensitivity == 120 && p.value.invertY)
        p.update(DeckStickTuning())
        let restored = DeckStickPreferences(defaults: defaults)
        restored.select("win.200")
        precondition(restored.value.precision == 80)
        restored.select("win.100")
        precondition(restored.value == DeckStickTuning())
        print("PASS per-game stick settings, separate Mac and Windows profiles, default reset")

        let race = DeckRacePreferences(defaults: defaults)
        race.select("win.100")
        race.update(.init(mode: .easy, lock: 55, size: 125, inverted: true))
        race.select("mac.100")
        precondition(!race.enabled)
        race.update(.init(mode: .standard, stickPedals: true))
        race.select("win.200")
        precondition(race.tuning == DeckRaceTuning())
        let fresh = DeckRacePreferences(defaults: defaults)
        fresh.select("win.100", available: false)
        precondition(!fresh.enabled && fresh.tuning.mode == .easy)
        fresh.select("win.100")
        precondition(fresh.enabled && fresh.tuning.lock == 55 && fresh.tuning.size == 125)
        fresh.turnOff()
        race.select("win.100")
        precondition(!race.enabled && race.tuning.inverted)
        race.select("mac.100")
        precondition(race.tuning.mode == .standard && race.tuning.stickPedals)
        race.select(nil)
        precondition(!race.enabled)
        print("PASS per-game steering, platform isolation, preserved bindings and disabled routes")

        let touch = DeckPointerPreferences(defaults: defaults)
        touch.select("win.100")
        touch.update {
            $0.style = .rts
            $0.map[.twoTap] = .shiftRight
            $0.keepPad = false
        }
        touch.update { $0.style = .novel; $0.map[.left] = .pageUp }
        for key in ["mac.100", "win.200"] {
            touch.select(key)
            precondition(touch.profile == DeckPointerProfile())
        }
        let reload = DeckPointerPreferences(defaults: defaults)
        reload.select("win.100")
        precondition(reload.profile.style == .novel && reload.profile.map[.left] == .pageUp)
        reload.update { $0.reset() }
        precondition(reload.profile.map == .preset(.novel))
        reload.update { $0.style = .rts }
        precondition(!reload.profile.keepPad && reload.profile.map[.twoTap] == .shiftRight)
        reload.select(nil)
        precondition(reload.profile == DeckPointerProfile())
        let size = CGSize(width: 1210, height: 834)
        precondition(reload.turnOrder(in: size) == nil)
        let controller = [CGRect(x: 40, y: 580, width: 140, height: 140)]
        let sidebar = [CGRect(x: 1150, y: 260, width: 48, height: 200)]
        func bar(visible: Bool) -> DeckPlayBar {
            DeckPlayBar(viewport: size, insets: .init(), visible: visible, showsLayouts: true,
                        obstacles: visible ? controller : [], report: { _ in },
                        keyboard: {}, toggleVisible: {}, layouts: {}, edit: {}, menu: {})
                .avoidingTouchControls(reload)
        }
        for platform in ["mac.", "win."] {
            let key = platform + "1086940"
            reload.select(key)
            precondition(reload.profile.style == .crpg && reload.profile.map.sidebar == .right)
            precondition(reload.turnOrder(in: size) == DeckCRPGLayout.turnOrder(in: size))
            // A controller can appear before the old sidebar disappears.
            reload.sidebarObstacles = sidebar
            precondition(bar(visible: false).obstacles == sidebar)
            precondition(bar(visible: true).obstacles == controller)
            precondition(bar(visible: true).turnOrder == DeckCRPGLayout.turnOrder(in: size))
            precondition(defaults.data(forKey: "GLaDiOS.pointer.v1." + key) == nil)
            reload.update { $0.style = .standard }
            let next = DeckPointerPreferences(defaults: defaults)
            next.select(key)
            precondition(next.profile.style == .standard)
            precondition(next.turnOrder(in: size) == nil)
            next.update {
                $0.style = .crpg
                $0.map.sidebar = .left
                $0.map.sidebarPosition = 780
                $0.map.twist = nil
                $0.map.stopPanAtRest = nil
            }
            reload.select(key)
            precondition(reload.profile.map.sidebar == .left && reload.profile.map.twist == nil)
            precondition(bar(visible: false).obstacles.isEmpty)
            precondition(reload.profile.map.sidebarPosition == 780 && reload.profile.map.stopPanAtRest == nil)
        }
        precondition(DeckMacButton.layout(0x24) == .key(115, "\u{f729}"))
        print("PASS isolated touch profiles, restart, per-profile reset and manual connection policy")
    }

    private static func switchController() {
        let id = UUID(), owner = UUID()
        var state = TouchGamepadState()
        let a = TouchPadAction.sample("A", x: 0, y: 0)
        state.configure([], keepConnected: true)
        precondition(!state.connected)
        state.configure([id], acceptingInput: false, keepConnected: true)
        precondition(!state.connected)
        state.configure([id])
        for _ in 0..<1000 {
            state.update(owner: owner, control: id, value: a)
            precondition(state.sample.buttons != 0)
            state.configure([], keepConnected: true)
            state.update(owner: owner, control: id, value: a)
            precondition(state.sample.buttons == 0 && !state.hasActiveTouches)
            precondition(!state.connected(to: 0, touchSlot: 2) && state.connected(to: 2, touchSlot: 2))
            state.configure([id], acceptingInput: false)
            precondition(state.connected(to: 2, touchSlot: 2) && !state.acceptingInput)
            state.configure([id])
            precondition(state.connected && !state.hasActiveTouches)
        }
        state.configure([])
        precondition(!state.connected)
        state.reserved = true
        state.configure([], keepConnected: true)
        precondition(state.connected(to: 0, touchSlot: 2) && !state.connected(to: 2, touchSlot: 2))
        print("PASS 1000 switches, neutral samples, no extra slot or premature connection")
    }

    @MainActor private static func layouts() {
        let name = "org.gladios.mac.layout." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let size = CGSize(width: 874, height: 402)
        let screen = ControlPresetScreen(width: size.width, height: size.height, left: 0, right: 0, top: 0, bottom: 0)
        let bg3 = DeckMacLayout(game: 1086940, preferences: defaults)
        bg3.resize(size, .zero)
        precondition(!bg3.visible && bg3.offersTouchSwitch && !bg3.touch.hasController)
        precondition(bg3.pointer.profile.style == .crpg)
        let labels = InputProbe()
        bg3.touch.target = labels
        for down in [true, false] {
            bg3.touch.sendShortcut(.key(0x12, down: down), commandForLabels: bg3.commandForLabels)
        }
        for down in [true, false] { bg3.touch.send(.key(0x12, down: down)) }
        precondition(labels.events == ["mod 227 true", "mod 227 false", "mod 226 true", "mod 226 false"])
        bg3.setVisible(true)
        precondition(DeckMacLayout(game: 1086940, preferences: defaults).visible)
        bg3.setVisible(false)
        precondition(!DeckMacLayout(game: 1086940, preferences: defaults).visible)
        // A fresh local card game must receive the first tap without a trip
        // through the controller menu. Do not write over a player's choice.
        let cards = DeckMacLayout(game: 2868840, preferences: defaults)
        cards.resize(size, .zero)
        precondition(!cards.visible && !cards.touch.hasController && cards.offersTouchSwitch)
        let visible = "GLaDiOS.mac.pad.v1.2868840.visible"
        precondition(defaults.object(forKey: visible) == nil)
        precondition(DeckMacLayout(game: 111, preferences: defaults).visible)
        cards.setVisible(true)
        precondition(cards.touch.hasController && DeckMacLayout(game: 2868840, preferences: defaults).visible)
        defaults.removeObject(forKey: visible)
        defaults.set(true, forKey: "iDeck.pad.visible")
        precondition(DeckMacLayout(game: 2868840, preferences: defaults).visible)
        cards.setVisible(false)
        precondition(!DeckMacLayout(game: 2868840, preferences: defaults).visible)
        defaults.removeObject(forKey: visible)
        defaults.removeObject(forKey: "iDeck.pad.visible")
        let editions: [UInt32] = [1671210, 1690940]
        for game in editions {
            let layout = DeckMacLayout(game: game, preferences: defaults)
            layout.resize(size, .zero)
            precondition(layout.kind == .arrows && layout.visible)
            precondition(layout.items.contains { $0.action == .keyStick(.arrows) })
            for key: Int32 in [0x5A, 0x58, 0x43] {
                precondition(layout.items.contains { $0.action == .key(key) })
            }
            layout.choose(.xbox)
            precondition(DeckMacLayout(game: game, preferences: defaults).kind == .xbox)
        }
        precondition(DeckMacLayout(game: 111, preferences: defaults).kind == .xbox)
        for game in editions {
            defaults.removeObject(forKey: "GLaDiOS.mac.pad.v1.\(game).style")
        }
        let legacy = ControlPresetLayout.keyboard(for: screen)
        defaults.set(try! JSONEncoder().encode(legacy), forKey: "iDeck.pad.keyboard")
        defaults.set("键盘和鼠标", forKey: "iDeck.pad.style")
        defaults.set(false, forKey: "iDeck.pad.visible")
        func load(_ game: UInt32) -> DeckMacLayout {
            let layout = DeckMacLayout(game: game, preferences: defaults)
            layout.resize(size, .zero)
            return layout
        }
        let first = load(111)
        for game in editions { precondition(load(game).kind == .pc) }
        precondition(DeckLayoutKind.pc.rawValue == "键盘和鼠标" && DeckLayoutKind.pc.storage == "keyboard")
        precondition(first.kind.title == (DeckLanguage.isChinese ? "键盘和鼠标" : "Keyboard & Mouse"))
        precondition(Set(DeckLayoutKind.allCases.map(\.title)).count == 3)
        precondition(!first.visible && first.kind == .pc && first.items.map(\.id) == legacy.map(\.id))
        first.choose(.arrows)
        let actions = first.items.map(\.action)
        precondition(first.visible && actions.contains(.keyStick(.arrows)))
        for key: Int32 in [0x5A, 0x58, 0x43, 0x41, 0x53, 0x44, 0x20, 0x1B, 0x0D] {
            precondition(actions.contains(.key(key)) && DeckMacButton.layout(key) != nil)
        }
        precondition(Set(actions).count == actions.count)
        first.edit()
        first.add(.key(0x56))
        first.finish()
        let reloaded = load(111)
        precondition(reloaded.kind == .arrows && reloaded.visible && reloaded.items.last?.action == .key(0x56))
        reloaded.choose(.pc)
        precondition(reloaded.items.map(\.id) == legacy.map(\.id))
        reloaded.choose(.arrows)
        precondition(reloaded.items.last?.action == .key(0x56))
        let other = load(222)
        precondition(!other.visible && other.kind == .pc && other.items.map(\.id) == legacy.map(\.id))
        other.choose(.arrows)
        precondition(!other.items.contains { $0.action == .key(0x56) })
        precondition(defaults.object(forKey: "iDeck.pad.visible") as? Bool == false)
        print("PASS per-game arrow controls, editing, legacy fallbacks and separate layouts")

        let full = load(333)
        full.choose(.xbox)
        let ids = full.items.map(\.id)
        let small = CGSize(width: 667, height: 375)
        let portrait = CGSize(width: 393, height: 852)
        let safe = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        func verify(_ size: CGSize, _ edges: UIEdgeInsets) {
            let buttons = DeckPadLayout(width: size.width, height: size.height, left: edges.left,
                                        right: edges.right, top: edges.top, bottom: edges.bottom).buttons()
            precondition(full.items.count == 18 && full.items.map(\.id) == ids)
            let occupied = DeckPlayLayout.controls(full.items, scale: full.scale, area: CGRect(origin: .zero, size: size))
            for (i, item) in full.items.enumerated() {
                let button = buttons[i]
                let d = BCDTouchGeometry.diameter(scale: item.scale, layoutScale: full.scale)
                precondition(item.action.padName == button.name && item.x == button.x && item.y == button.y)
                precondition(abs(d - button.diameter) < 0.001)
                let frame = BCDTouchGeometry.size(item.shape, diameter: d)
                precondition(occupied[i].size == frame)
                let minimum = ["View", "Menu"].contains(button.name) ? 28.0 : 44.0
                precondition(min(frame.width, frame.height) >= minimum - 0.001)
            }
        }
        // A layout change must release a held trigger even when its ID
        // survives. A delayed lift must not cancel the next finger.
        let target = InputProbe()
        full.touch.target = target
        let trigger = full.items.first { $0.action.padName == "RT" }!.id
        let previous = UUID(), next = UUID()
        full.touch.touch(owner: previous, control: trigger, value: TouchPadAction.sample("RT"))
        target.expect(["mouse 0 true"])
        full.resize(small, .zero)
        verify(small, .zero)
        target.expect(["mouse 0 false"])
        full.touch.touch(owner: next, control: trigger, value: TouchPadAction.sample("RT"))
        full.touch.touch(owner: previous, control: trigger, value: nil)
        target.expect(["mouse 0 true"])
        full.touch.touch(owner: next, control: trigger, value: nil)
        target.expect(["mouse 0 false"])
        full.edit()
        full.resize(portrait, safe)
        verify(portrait, safe)
        precondition(!full.changed)
        full.move(ids[0], x: 0.4, y: 0.6)
        let draft = full.items
        full.resize(small, .zero)
        precondition(full.changed && full.items == draft)
        full.revert()
        verify(small, .zero)
        full.finish()
        let key = "GLaDiOS.mac.pad.v1.333.controller"
        precondition(defaults.data(forKey: key) == nil)
        full.edit()
        full.move(full.items[0].id, x: 0.41, y: 0.62)
        let edited = full.items
        full.finish()
        let disk = defaults.data(forKey: key)
        full.resize(portrait, safe)
        precondition(disk != nil && defaults.data(forKey: key) == disk)
        precondition(full.items == edited && load(333).items == edited)
        print("PASS full controller sizes, rotation, editor undo and saved positions")
    }

    @MainActor static func main() {
        let bridge: DeckSessionBridge.Type = DeckMacSession.self
        precondition(bridge.usesUnrealReads == false)
        DeckMacSession.usesUnrealReads = true
        precondition(bridge.usesUnrealReads == true)
        DeckMacSession.usesUnrealReads = false
        if let requested = CommandLine.arguments.last, requested == "en" || requested == "zh-Hans" {
            precondition(DeckLanguage.current.rawValue == requested)
            precondition(DeckLabLanguage.usesChinese == (requested == "zh-Hans"))
            print("Testing controller labels in " + requested)
        }
        externalPad()
        layouts()
        preferences()
        switchController()
        pointerTakeover()
        for (width, height) in [(874.0, 402.0), (1133.0, 744.0)] {
            let screen = ControlPresetScreen(width: width, height: height, left: 40, right: 40, top: 0, bottom: 20)
            let controls = ControlPresetLayout.xbox(for: screen).map(BCDTouchItem.init(stored:))
            let pc = ControlPresetLayout.keyboard(for: screen).map(BCDTouchItem.init(stored:))
            let size = CGSize(width: width, height: height)
            let swipe = DeckPadAreas.presented(controls, size: size, swipe: true)
            let firstStick = swipe.first!
            let area = firstStick.ownZone!
            let center = CGPoint(x: firstStick.x * width, y: firstStick.y * height)
            precondition(firstStick.action.padName == "RS" && firstStick.id == controls[1].id)
            precondition(controls[1].ownZone == nil && Set(swipe.map(\.id)) == Set(controls.map(\.id)))
            precondition(DeckPadAreas.contains(center, center: center, zone: area, size: size))
            precondition(!DeckPadAreas.contains(CGPoint(x: center.x, y: 65), center: center, zone: area, size: size))
            precondition(!DeckPadAreas.contains(CGPoint(x: 0.31 * width, y: center.y), center: center, zone: area, size: size))
            precondition(DeckPadAreas.presented(pc, size: size, swipe: true) == pc)
            let mirrored = DeckPadAreas.swipeZone(x: 0.1, y: 0.8, in: size)
            let home = CGPoint(x: width * 0.1, y: height * 0.8)
            precondition(DeckPadAreas.contains(home, center: home, zone: mirrored, size: size))
            precondition(!DeckPadAreas.contains(center, center: home, zone: mirrored, size: size))
            var edited = controls
            edited[1].zone = .defaultZone
            precondition(DeckPadAreas.presented(edited, size: size, swipe: true)[0].ownZone == .defaultZone)
            let hitTest = DeckMacLayout(game: 42)
            hitTest.items = [controls[1]]
            DeckStickPreferences.shared.select("test.hit." + UUID().uuidString)
            let blank = CGPoint(x: 0.58 * width, y: 0.47 * height)
            precondition(hitTest.hitsControl(center, in: size) && !hitTest.hitsControl(blank, in: size))
            DeckStickPreferences.shared.update(DeckStickTuning(mode: .swipe))
            precondition(hitTest.hitsControl(blank, in: size))
            precondition(!hitTest.hitsControl(CGPoint(x: blank.x, y: 20), in: size))
            // Offset zones replace the previous home and the automatic
            // swipe area. The editor still selects the visible home circle.
            var moved = controls[1]
            moved.x = 0.7
            moved.y = 0.5
            moved.zone = .init(w: 0.16, h: 0.2, ox: -0.3, oy: 0)
            let old = CGPoint(x: width * 0.7, y: height * 0.5)
            let relocated = CGPoint(x: width * 0.4, y: height * 0.5)
            hitTest.items = [moved]
            precondition(!hitTest.hitsControl(old, in: size) && hitTest.hitsControl(relocated, in: size))
            var map = DeckPadHitMap()
            var builds = 0
            func items() -> [BCDTouchItem] { builds += 1; return [moved] }
            func accepts(_ p: CGPoint, editing: Bool = false) -> Bool {
                map.contains(p, in: size, scale: 1, swipe: true,
                             floating: true, editing: editing, items: items())
            }
            precondition(!accepts(old) && accepts(relocated) && builds == 1)
            precondition(accepts(old, editing: true) && !accepts(relocated, editing: true) && builds == 2)
            map.invalidate()
            precondition(!accepts(old) && builds == 3)
            hitTest.items = [controls.first { $0.action.padName == "RT" }!]
            let trigger = hitTest.items[0]
            let corner = CGPoint(x: trigger.x * width + trigger.scale * 45, y: trigger.y * height)
            precondition(hitTest.hitsControl(corner, in: size))
            hitTest.scale = 0.5
            precondition(!hitTest.hitsControl(corner, in: size))
            hitTest.items = []
            precondition(!hitTest.hitsControl(center, in: size) && !hitTest.hitsControl(blank, in: size))
            DeckStickPreferences.shared.update(DeckStickTuning())
            let probe = InputProbe()
            let input = DeckTouch()
            input.target = probe
            input.configure(controls)
            precondition(probe.controllerActive)
            let first = UUID(), second = UUID()
            func send(_ name: String, _ down: Bool, owner: UUID = first, x: Double = 0, y: Double = 0) {
                let id = controls.first { $0.action == .pad(name) }!.id
                input.touch(owner: owner, control: id, value: down ? TouchPadAction.sample(name, x: x, y: y) : nil)
            }
            send("B", true)
            send("Menu", true, owner: second)
            send("B", false)
            probe.expect(["key 53 true"])
            send("Menu", false, owner: second)
            probe.expect(["key 53 false"])
            for (button, code) in [("A", 36), ("X", 14), ("Y", 49), ("D↑", 126), ("D←", 123)] {
                send(button, true)
                send(button, false)
                probe.expect(["key \(code) true", "key \(code) false"])
            }
            input.servicePrompt(true)
            precondition(input.acceptsPromptTap && !probe.controllerActive)

            // A neutral stick still owns its finger. A swipe can also stop
            // sending motion before lift. Neither permits a second tap.
            for stick in ["LS", "RS"] {
                send(stick, true)
                precondition(!input.acceptsPromptTap && probe.controllerActive, "stick down at center")
                send(stick, true, x: 1)
                precondition(!input.acceptsPromptTap && probe.controllerActive)
                send(stick, true, x: 0)
                precondition(!input.acceptsPromptTap && probe.controllerActive, "centered before lift")
                send("A", true, owner: second)
                send("A", false, owner: second)
                precondition(!input.acceptsPromptTap && probe.controllerActive, "stick is still held")
                send(stick, false)
                precondition(input.acceptsPromptTap && !probe.controllerActive)
                let motion = stick == "LS" ? ["key 2 true", "key 2 false"] : []
                probe.expect(motion + ["key 36 true", "key 36 false"])
            }

            // A full pad may also contain mouse buttons added in the editor.
            let right = BCDTouchItem(id: UUID(), x: 0.5, y: 0.3, scale: 0.8, action: .mouseRight, padLink: nil)
            input.configure(controls + [right])
            input.send(.mouse(BCDTouchEvent.rightDown))
            precondition(!input.acceptsPromptTap && probe.controllerActive, "custom button is held")
            input.send(.mouse(BCDTouchEvent.rightUp))
            precondition(input.acceptsPromptTap && !probe.controllerActive)
            probe.expect(["mouse 1 true", "mouse 1 false"])

            // Neither releasing a second owner nor losing a swipe vector
            // releases a custom button held by another contact.
            input.send(.mouse(BCDTouchEvent.rightDown))
            input.send(.mouse(BCDTouchEvent.rightDown))
            send("RS", true)
            input.send(.mouse(BCDTouchEvent.rightUp))
            send("RS", false)
            precondition(!input.acceptsPromptTap && probe.controllerActive)
            input.releaseButtons()
            precondition(input.acceptsPromptTap && !probe.controllerActive)
            input.send(.mouse(BCDTouchEvent.rightUp))
            probe.expect(["mouse 1 true", "mouse 1 false"])
            input.configure(controls)
            send("RT", true)
            precondition(!input.acceptsPromptTap && probe.controllerActive)
            send("A", true, owner: second)
            send("RT", false)
            precondition(probe.controllerActive)
            send("A", false, owner: second)
            precondition(input.acceptsPromptTap && !probe.controllerActive)
            probe.expect(["mouse 0 true", "key 36 true", "mouse 0 false", "key 36 false"])
            input.servicePrompt(false)
            precondition(!input.acceptsPromptTap && probe.controllerActive)
            send("LS", true, y: 1)
            send("LS", true, x: 1)
            send("LS", false)
            probe.expect(["key 13 true", "key 13 false", "key 2 true", "key 2 false"])
            send("RT", true)
            input.send(.mouse(BCDTouchEvent.leftDown))
            send("RT", false)
            input.send(.mouse(BCDTouchEvent.leftUp))
            probe.expect(["mouse 0 true", "mouse 0 false"])
            send("LT", true)
            input.configure(pc)
            precondition(!probe.controllerActive)
            send("LT", false)
            send("B", true)
            probe.expect(["mouse 1 true", "mouse 1 false"])
            let p = CGPoint(x: 72, y: 54)
            input.send(.mouse(BCDTouchEvent.leftDown))
            input.sendPointer(.button(0, down: true, at: p), from: probe)
            input.sendPointer(.point(.zero), from: probe)
            input.sendPointer(.button(0, down: false, at: p), from: probe)
            probe.expect(["mouse 0 true", "point 72 54", "point 0 0"])
            input.send(.mouse(BCDTouchEvent.leftUp))
            input.sendPointer(.wheel(-2, at: p), from: probe)
            input.sendPointer(.key(0x21, down: true), from: probe)
            input.sendPointer(.key(0x21, down: false), from: probe)
            input.sendPointer(.key(0x22, down: true), from: probe)
            input.configure(pc)
            probe.expect(["mouse 0 false", "point 72 54", "scroll -2", "key 116 true", "key 116 false",
                          "key 121 true", "key 121 false"])
            input.send(.key(0x20, down: true))
            input.send(.wheel(-120))
            probe.testWindow.receivesInput = false
            input.releaseButtons()
            input.send(.key(0x20, down: false))
            input.send(.key(0x1B, down: true))
            probe.expect(["key 49 true", "scroll -1", "key 49 false"])
            probe.testWindow.receivesInput = true
            input.configure(controls)
            send("A", true)
            input.discardButtons()
            probe.testWindow.receivesInput = false
            input.releaseButtons()
            send("A", false)
            probe.expect(["key 36 true"])
            probe.testWindow.receivesInput = true
            send("A", true)
            send("A", false)
            probe.expect(["key 36 true", "key 36 false"])
            print("PASS GLaDiOS controls \(Int(width))x\(Int(height)), \(controls.count) pad and \(pc.count) keyboard controls")
        }
    }
}
