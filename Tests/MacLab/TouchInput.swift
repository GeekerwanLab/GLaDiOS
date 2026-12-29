// SPDX-License-Identifier: GPL-3.0-only
import UIKit
import GameController

// In-process responder tests only. Never post events to the system or a game.
@MainActor private final class TestWindow: UIWindow {
    var receivesInput = true
    override var isKeyWindow: Bool { receivesInput }
}

@MainActor private final class InputProbe: UIView, DeckInputTarget {
    let testWindow = TestWindow(frame: .zero)
    override var window: UIWindow? { testWindow }
    var events = [String]()
    var onKeyDown: (() -> Void)?
    private(set) var controllerActive = false
    func canRequestQuit() -> Bool { false }
    func requestQuit() { preconditionFailure("unexpected quit") }
    func setControllerActive(_ active: Bool) { controllerActive = active }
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
            let control = String(cString: DeckMacAdapterNames(870780, mapped))
            precondition(control == (mapped ? "GameController" : ""))
            for game: UInt32 in [1091500, 1086940, 1145350, 1332010, 1601580, 275850] {
                let original = String(cString: DeckMacAdapterNames(game, mapped))
                precondition(original == (mapped ? "GameController:MetalFX" : "MetalFX"))
            }
        }
        let control = adapters(870780)
        precondition(control == (DeckMacSession.mapsGamepad ? "GameController" : ""))
        precondition(adapters(1091500) == "GameController:MetalFX" && DeckMacSession.mapsGamepad)
        precondition(adapters(1086940) == "MetalFX" && !DeckMacSession.mapsGamepad)
        precondition(adapters(1145350) == "MetalFX" && !DeckMacSession.mapsGamepad)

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
        input.send(.mouse(BCDTouchEvent.leftDown))
        input.follow(nil)
        probe.expect(["mouse 0 true"])
        input.send(.mouse(BCDTouchEvent.leftUp))
        probe.expect(["mouse 0 false"])
        input.mappingPaused = true
        input.follow(pad)
        input.follow(nil)
        probe.expect([])
        input.mappingPaused = false
        input.follow(pad)
        input.discardButtons()
        input.releaseButtons()
        probe.expect(["mouse 0 true"])

        pad.rightTrigger.setValue(0)
        pad.leftThumbstick.setValueForXAxis(0.3, yAxis: 0)
        let stick = BCDTouchItem(id: UUID(), x: 0.5, y: 0.3, scale: 1, action: .pad("LS"), padLink: nil)
        input.configure([stick])
        input.follow(pad)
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
    }

    @MainActor private static func layouts() {
        let name = "org.gladios.mac.layout." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let size = CGSize(width: 874, height: 402)
        let screen = ControlPresetScreen(width: size.width, height: size.height, left: 0, right: 0, top: 0, bottom: 0)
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
        if let requested = CommandLine.arguments.last, requested == "en" || requested == "zh-Hans" {
            precondition(DeckLanguage.current.rawValue == requested)
            precondition(DeckLabLanguage.usesChinese == (requested == "zh-Hans"))
            print("Testing controller labels in " + requested)
        }
        externalPad()
        layouts()
        preferences()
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
