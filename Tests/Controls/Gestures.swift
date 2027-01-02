// SPDX-License-Identifier: GPL-3.0-only
import XCTest

@MainActor final class ControlGestures: XCTestCase {
    let app = XCUIApplication()
    private func launch(mode: String = "touch", hidden: Bool = false, swipe: Bool = false,
                        takeover: Double = 0, lifetime: Bool = false, mac: Bool = false,
                        clientPrompt: Bool = false, profile: String = "standard", never: Bool = false,
                        language: String = "zh-Hans", resume: Bool = false,
                        letterbox: Bool = false, chord: Bool = false, layout: String? = nil) {
        continueAfterFailure = false
        app.launchArguments = ["-pointer", mode, "-hidden", hidden ? "YES" : "NO", "-swipe", swipe ? "YES" : "NO"]
        app.launchArguments += ["-takeover", String(takeover), "-lifetime", lifetime ? "YES" : "NO"]
        app.launchArguments += ["-mac", mac ? "YES" : "NO", "-clientPrompt", clientPrompt ? "YES" : "NO"]
        if let layout { app.launchArguments += ["-testLayout", layout] }
        app.launchArguments += ["-profile", profile, "-never", never ? "YES" : "NO", "-AppleLanguages", "(\(language))",
                                "-resumeProfile", resume ? "YES" : "NO"]
        app.launchArguments += ["-letterbox", letterbox ? "YES" : "NO", "-chord", chord ? "YES" : "NO"]
        app.launchEnvironment["MADEIRA_DESKTOP"] = mode == "desktop" ? "1" : "0"
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.staticTexts["trace"].waitForExistence(timeout: 6))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func trace() -> [String: Int] {
        let text = app.staticTexts["trace"].value as? String ?? ""
        let entries = text.split(separator: " ").map { $0.split(separator: "=") }
        let values = Dictionary(uniqueKeysWithValues: entries.map { (String($0[0]), Int($0[1])!) })
        XCTAssertEqual(values["ready"], 1)
        return values
    }

    func testMacKeyOwnershipAfterResize() {
        app.launchEnvironment["DECK_TEST_MAC_KEYS"] = "1"
        launch(mac: true)
        let completed = NSPredicate(format: "value CONTAINS %@", "keyCheck=1")
        let done = expectation(for: completed, evaluatedWith: app.staticTexts["trace"])
        wait(for: [done], timeout: 8)
        let result = trace()
        XCTAssertEqual(result["keyLifetime"], 8, "\(result)")
    }

    func testFingerIsolation() {
        for mode in ["touch", "absolute", "relative", "desktop", "direct"] {
            launch(mode: mode)
            let start = point(0.34, 0.45)
            start.tap()
            start.press(forDuration: 0.56, thenDragTo: point(0.43, 0.68))
            app.otherElements["game"].twoFingerTap()
            let state = trace()
            XCTAssertGreaterThanOrEqual(state["contacts"] ?? 0, 4, "\(mode) \(state)")
            for event in ["extras", "cursor", "pointer", "down", "move", "up"] {
                XCTAssertNil(state[event], "\(mode) \(state)")
            }
            app.terminate()
        }
    }

    func testHidingPadRestoresClicks() {
        launch(hidden: true)
        point(0.3, 0.4).tap()
        let state = trace()
        XCTAssertEqual(state["down"], 1)
        XCTAssertEqual(state["up"], 1)
    }

    func testRacingPedalsAndWheel() {
        for mode in ["standard", "easy"] {
            app.launchArguments = ["-raceMode", mode, "-AppleLanguages", "(zh-Hans)"]
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            let traceLabel = app.staticTexts["trace"]
            XCTAssertTrue(traceLabel.waitForExistence(timeout: 6))
            let width = Int(app.frame.width)
            let ready = expectation(for: NSPredicate(format: "value CONTAINS %@", "raceWidth=\(width)"),
                                    evaluatedWith: traceLabel)
            wait(for: [ready], timeout: 5)
            let sample = trace()
            func key(_ name: String) -> XCUICoordinate {
                return point(0, 0).withOffset(CGVector(dx: sample["x." + name]!, dy: sample["y." + name]!))
            }
            if mode == "standard" {
                let gas = key("gas")
                gas.press(forDuration: 0.12, thenDragTo: gas.withOffset(CGVector(dx: 0, dy: -70)))
                XCTAssertGreaterThan(trace()["feathered"] ?? 0, 0)
                XCTAssertEqual(trace()["neutral"], 1)
            } else {
                XCTAssertNil(sample["x.gas"])
                XCTAssertEqual(sample["gas"], 255)
                key("secondBrake").press(forDuration: 0.15)
                XCTAssertEqual(trace()["gas"], 255)
                XCTAssertGreaterThan(trace()["braked"] ?? 0, 0)
            }
            let before = trace()["braked"] ?? 0
            key("brake").press(forDuration: 0.12)
            XCTAssertGreaterThan(trace()["braked"] ?? 0, before)
            let wheel = key("wheel")
            for dx in [-100, 100] {
                wheel.press(forDuration: 0.05, thenDragTo: wheel.withOffset(CGVector(dx: dx, dy: 0)))
            }
            key("A").tap()
            let final = trace()
            for event in ["turnedLeft", "turnedRight", "handbrake"] { XCTAssertNotNil(final[event], "\(event) \(final)") }
            XCTAssertEqual(final["brake"], 0)
            XCTAssertEqual(final["gas"], mode == "easy" ? 255 : 0)
            for event in ["overlap", "down", "up", "pointer"] { XCTAssertNil(final[event]) }
            app.terminate()
        }
    }

    func testPointAndClickProfilesAndLegacyExclusion() {
        launch(mode: "relative", hidden: true, profile: "rts")
        let target = point(0.35, 0.45)
        target.tap()
        target.press(forDuration: 0.08, thenDragTo: point(0.64, 0.64))
        target.press(forDuration: 0.55)
        app.otherElements["game"].twoFingerTap()
        let events = trace()
        XCTAssertEqual(events["down"], 2)
        XCTAssertEqual(events["up"], 2)
        XCTAssertGreaterThan(events["move"] ?? 0, 0)
        XCTAssertEqual(events["rightDown"], 2)
        XCTAssertEqual(events["rightUp"], 2)
        XCTAssertNil(events["extras"])
        app.otherElements["game"].pinch(withScale: 0.55, velocity: -1.1)
        let zoom = trace()
        XCTAssertLessThan(zoom["wheel"] ?? 0, 0)
        XCTAssertNil(zoom["keyDown"])
        XCTAssertEqual(zoom["rightDown"], 2)
        XCTAssertEqual(zoom["down"], 2)
        app.terminate()

        launch(mode: "direct", hidden: true, profile: "crpg")
        point(0.25, 0.45).press(forDuration: 0.08, thenDragTo: point(0.68, 0.4))
        XCTAssertGreaterThan(trace()["move"] ?? 0, 0)
        XCTAssertNil(trace()["down"])
        app.terminate()

        launch(mode: "desktop", hidden: true, profile: "novel")
        point(0.45, 0.75).press(forDuration: 0.08, thenDragTo: point(0.44, 0.25))
        XCTAssertEqual(trace()["wheel"], 1)
        app.otherElements["game"].pinch(withScale: 0.55, velocity: -1.1)
        XCTAssertEqual(trace()["wheel"], 1)
        XCTAssertNil(trace()["keyDown"])
        XCTAssertNil(trace()["down"])
        app.otherElements["game"].twoFingerTap()
        XCTAssertEqual(trace()["keyDown"], 1)
        XCTAssertEqual(trace()["keyUp"], 1)
        point(0.4, 0.6).tap()
        XCTAssertEqual(trace()["down"], 1)
        XCTAssertEqual(trace()["up"], 1)
        XCTAssertNil(trace()["extras"])
    }

    // Exercise UIKit, the selected recognizer and the actual guest adapter.
    // Checking both edges catches a drag that looks right but stays pressed.
    private func play(_ profile: String, mac: Bool) {
        launch(hidden: true, mac: mac, profile: profile, language: mac ? "en" : "zh-Hans")
        defer { app.terminate() }
        let board = app.otherElements["game"]
        let a = point(0.35, 0.62), b = point(0.61, 0.36)
        let right = point(0.65, 0.62), top = point(0.35, 0.25)
        let cursor = mac ? "macPoint" : "move", wheel = mac ? "macScroll" : "wheel"
        let key = mac ? "macKeyDown" : "keyDown"
        let left = mac ? "macButton0" : "down"
        let secondary = mac ? "macButton1" : "rightDown"
        let middle = mac ? "macButton2" : "middleDown"
        func count(_ output: String) -> Int { trace()[output] ?? 0 }
        func drag(_ end: XCUICoordinate, hold: TimeInterval = 0.06) {
            a.press(forDuration: hold, thenDragTo: end)
        }
        func keyPress(_ vk: Int, macCode: Int, count amount: Int) {
            let state = trace()
            XCTAssertEqual(state["lastKey"], mac ? macCode : vk, "\(profile) \(state)")
            XCTAssertEqual(state[key], amount, "\(profile) \(state)")
        }
        let selects = profile != "grid"
        a.tap()
        XCTAssertEqual(count(left), selects ? 1 : 0, profile)
        var clicks = selects ? 1 : 0, commands = 0, pans = 0, keys = 0
        switch profile {
        case "rts", "builder":
            drag(b)
            XCTAssertGreaterThan(count(cursor), 1)
            clicks += 1
            a.press(forDuration: 0.63)
            board.twoFingerTap()
            commands += 2
            board.pinch(withScale: 0.55, velocity: -1.1)
            XCTAssertLessThan(count(wheel), 0)
        case "crpg", "adventure":
            drag(b)
            XCTAssertGreaterThan(count(cursor), 1)
            a.press(forDuration: 0.57)
            commands += 1
            board.twoFingerTap()
            if profile == "adventure" { keys = 1; keyPress(27, macCode: 53, count: 1) }
            else { commands += 1 }
        case "novel":
            drag(top)
            XCTAssertEqual(count(wheel), 1)
            drag(right)
            XCTAssertEqual(count(wheel), 1)
            board.twoFingerTap()
            keys = 1
            keyPress(32, macCode: 49, count: 1)
        case "cards":
            drag(b, hold: 0.6)
            XCTAssertEqual(count(left), 1)
            XCTAssertGreaterThan(count(cursor), 1)
            drag(b)
            clicks += 1
            board.twoFingerTap()
            commands += 1
        case "grid":
            drag(right, hold: 0.96)
            keyPress(39, macCode: 124, count: 1)
            drag(top)
            keyPress(38, macCode: 126, count: 2)
            a.press(forDuration: 0.95)
            board.twoFingerTap()
            keys = 3
            keyPress(13, macCode: 36, count: 3)
        case "tactics":
            drag(b)
            pans = 1
            drag(b, hold: 0.55)
            board.twoFingerTap()
            commands += 1
            board.pinch(withScale: 0.55, velocity: -1.1)
            XCTAssertLessThan(count(wheel), 0)
        case "action":
            drag(b)
            drag(b, hold: 0.4)
            clicks += 2
            board.twoFingerTap()
            commands += 1
        case "survival":
            drag(right)
            keyPress(68, macCode: 2, count: 1)
            drag(top, hold: 0.56)
            keyPress(87, macCode: 13, count: 2)
            board.twoFingerTap()
            keys = 3
            keyPress(27, macCode: 53, count: 3)
        case "inventory":
            drag(top)
            XCTAssertLessThan(count(wheel), 0)
            XCTAssertEqual(count(left), 1)
            drag(b, hold: 0.6)
            clicks += 1
            board.twoFingerTap()
            commands += 1
        case "custom":
            drag(b)
            a.press(forDuration: 0.55)
            board.twoFingerTap()
        default: XCTFail(profile)
        }
        let state = trace()
        let context = "\(profile) mac=\(mac) \(state)"
        XCTAssertEqual(state[left, default: 0], clicks, context)
        XCTAssertEqual(state[secondary, default: 0], commands, context)
        XCTAssertEqual(state[middle, default: 0], pans, context)
        XCTAssertEqual(state[key, default: 0], keys, context)
        XCTAssertEqual(state[mac ? "macKeyUp" : "keyUp", default: 0], keys, context)
        if mac {
            XCTAssertEqual(state["macUp", default: 0], clicks + commands + pans, context)
            XCTAssertNil(state["pointer"], context)
        } else {
            XCTAssertEqual(state["up", default: 0], clicks, context)
            XCTAssertEqual(state["rightUp", default: 0], commands, context)
            XCTAssertEqual(state["middleUp", default: 0], pans, context)
            XCTAssertNil(state["overlap"], context)
        }
        XCTAssertNil(state["extras"], context)
    }

    func testCRPGShortcuts() {
        for mac in [false, true] {
            launch(hidden: true, mac: mac, profile: "crpg", language: mac ? "en" : "zh-Hans")
            defer { app.terminate() }
            func key(_ name: String) -> XCUIElement { app.buttons["session.crpg." + name] }
            let aim = key("confirm")
            XCTAssertTrue(aim.waitForExistence(timeout: 5))
            XCTAssertEqual(aim.label, mac ? "Confirm" : "确认")
            XCTAssertGreaterThanOrEqual(aim.frame.height, 44)
            XCTAssertGreaterThanOrEqual(aim.frame.width, 44)
            let a = point(0.35, 0.46), b = point(0.55, 0.57)
            let moves = mac ? "macPoint" : "move"
            let clicks = mac ? "macButton0" : "down"
            a.press(forDuration: 0.05, thenDragTo: b)
            let before = trace()
            XCTAssertGreaterThan(before[moves] ?? 0, 0)
            XCTAssertNil(before[clicks])
            aim.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: b)
            XCTAssertGreaterThan(trace()[mac ? "macLook" : "relative"] ?? 0, 0)
            XCTAssertNil(trace()[clicks])
            aim.tap()
            key("cancel").tap()
            XCTAssertEqual(trace()["lastKey"], mac ? 53 : 27)
            XCTAssertNil(trace()[mac ? "macButton1" : "rightDown"])
            key("cancel").press(forDuration: 0.6)
            XCTAssertEqual(trace()[clicks], 1)
            XCTAssertEqual(trace()[mac ? "macButton1" : "rightDown"], 1)
            XCTAssertEqual(trace()[moves], before[moves])
            a.press(forDuration: 0.65, thenDragTo: b)
            XCTAssertEqual(trace()[clicks], 2)
            XCTAssertEqual(trace()[mac ? "macButton1" : "rightDown"], 1)
            key("highlight").press(forDuration: 0.3)
            if mac {
                XCTAssertEqual(trace()["modifierDown"], 227)
                XCTAssertEqual(trace()["modifierUp"], 227)
            } else {
                XCTAssertEqual(trace()["lastKey"], 18)
                XCTAssertEqual(trace()["keyUp"], 2)
            }
            let target = aim.frame
            key("more").tap()
            XCTAssertTrue(key("turn").waitForExistence(timeout: 3))
            XCTAssertEqual(aim.frame, target)
            let down = mac ? "macKeyDown" : "keyDown"
            let party = key("party")
            let tablet = app.frame.width >= 1000 && app.frame.height >= 650
            if tablet {
                // A target under the timer must reach the game, even though
                // the point is inside the bounding box of the expanded strip.
                XCTAssertGreaterThan(party.frame.minY, aim.frame.maxY)
                XCTAssertGreaterThan(key("tactical").frame.minY, aim.frame.maxY)
                let opening = app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: party.frame.midX, dy: aim.frame.midY))
                opening.tap()
                XCTAssertEqual(trace()[clicks], 3)
                XCTAssertTrue(party.isHittable)
            }
            let start = trace()[down] ?? 0
            party.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.6, thenDragTo: b)
            XCTAssertEqual(trace()[down], start)
            XCTAssertTrue(party.isHittable)
            for (name, hold, vk, code) in [("party", true, 73, 34), ("party", false, 9, 48),
                                          ("map", false, 77, 46)] {
                if hold { key(name).press(forDuration: 0.6) } else { key(name).tap() }
                XCTAssertTrue(party.waitForNonExistence(timeout: 3))
                let opened = trace()
                XCTAssertEqual(opened["lastKey"], mac ? code : vk)
                XCTAssertEqual(opened[down], opened[mac ? "macKeyUp" : "keyUp"])
                XCTAssertEqual(aim.frame, target)
                XCTAssertTrue(key("cancel").isHittable)
                key("more").tap()
                XCTAssertTrue(party.waitForExistence(timeout: 3))
            }
            for (name, vk, code) in [("jump", 90, 6),
                                     ("tactical", 79, 31), ("center", 36, 115)] {
                key(name).tap()
                XCTAssertEqual(trace()["lastKey"], mac ? code : vk)
            }
            let count = trace()[down] ?? 0
            key("turn").tap()
            XCTAssertEqual(trace()[down], count)
            key("turn").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.6, thenDragTo: b)
            XCTAssertEqual(trace()[down], count)
            key("turn").press(forDuration: 0.6)
            XCTAssertEqual(trace()["lastKey"], mac ? 49 : 32)
            XCTAssertEqual(trace()[down], count + 1)
            XCTAssertEqual(trace()[mac ? "macKeyUp" : "keyUp"], count + 1)
            let handle = key("more").frame
            key("fold").tap()
            XCTAssertFalse(aim.exists)
            XCTAssertEqual(key("unfold").frame, handle)
            key("unfold").tap()
            XCTAssertTrue(aim.isHittable)
            key("more").press(forDuration: 0.62)
            XCTAssertTrue(key("unfold").waitForExistence(timeout: 2))
            key("unfold").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.08, thenDragTo: point(0.19, 0.31))
            XCTAssertTrue(key("unfold").isHittable)
            XCTAssertLessThan(key("unfold").frame.midX, app.frame.midX)
            XCTAssertLessThan(key("unfold").frame.midY, handle.midY)
            key("unfold").tap()
            XCTAssertLessThan(aim.frame.midX, app.frame.midX)
            XCTAssertTrue(aim.isHittable)
            if mac {
                // Check both states. Moving the bar onto the portraits
                // when the pad appears can also swallow the next tap.
                let pad = app.buttons["session.bar.pad"]
                let bar = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session.bar."))
                let row = CGRect(x: app.frame.width * 0.32, y: 0,
                                 width: app.frame.width * 0.36, height: app.frame.height * 0.12)
                for enabled in [true, false] {
                    XCTAssertTrue(pad.isHittable)
                    XCTAssertFalse(bar.allElementsBoundByIndex.contains { $0.frame.intersects(row) })
                    pad.tap()
                    if enabled {
                        XCTAssertTrue(aim.waitForNonExistence(timeout: 3))
                    } else {
                        XCTAssertTrue(aim.waitForExistence(timeout: 3))
                    }
                }
                XCTAssertTrue(aim.isHittable)
            }
            XCTAssertEqual(trace()[clicks], tablet ? 3 : 2)
        }
    }

    func testCRPGCamera() {
        for mac in [false, true] {
            launch(hidden: true, mac: mac, profile: "crpg", language: mac ? "zh-Hans" : "en")
            defer { app.terminate() }
            let game = app.otherElements["game"]
            let down = mac ? "macKeyDown" : "keyDown"
            let up = mac ? "macKeyUp" : "keyUp"
            let wheel = mac ? "macScroll" : "wheel"
            let key = app.buttons["session.crpg.highlight"]
            XCTAssertTrue(key.waitForExistence(timeout: 5))
            XCTAssertEqual(key.label, mac ? "高亮" : "Reveal")
            game.rotate(.pi / 3, withVelocity: 2)
            let turned = trace()
            XCTAssertGreaterThan(turned[down] ?? 0, 0)
            XCTAssertEqual(turned[down], turned[up])
            XCTAssertTrue((mac ? [12, 14] : [81, 69]).contains(turned["lastKey"] ?? -1), "\(turned)")
            XCTAssertNil(turned[wheel])
            game.pinch(withScale: 0.55, velocity: -1.1)
            let zoomed = trace()
            XCTAssertLessThan(zoomed[wheel] ?? 0, 0)
            XCTAssertEqual(zoomed[down], turned[down])
            XCTAssertNil(zoomed[mac ? "macButton0" : "down"])
            XCTAssertNil(zoomed[mac ? "macButton1" : "rightDown"])
        }
    }

    func testWindowsSelectionAndReading() {
        for style in ["rts", "crpg", "novel", "cards", "builder", "adventure"] { play(style, mac: false) }
    }

    func testWindowsMovementAndInventory() {
        for style in ["grid", "tactics", "action", "survival", "inventory", "custom"] { play(style, mac: false) }
    }

    func testMacSelectionAndReading() {
        for style in ["rts", "crpg", "novel", "cards", "builder", "adventure"] { play(style, mac: true) }
    }

    func testMacMovementAndInventory() {
        for style in ["grid", "tactics", "action", "survival", "inventory", "custom"] { play(style, mac: true) }
    }

    func testProfileRespectsPadNeverAndInFlightTakeover() {
        for hidden in [false, true] {
            launch(hidden: hidden, profile: "novel", never: hidden)
            point(0.34, 0.45).tap()
            point(0.34, 0.45).press(forDuration: 0.6)
            app.otherElements["game"].twoFingerTap()
            let events = trace()
            for event in ["pointer", "keyDown", "keyUp", "down", "move", "up"] {
                XCTAssertNil(events[event], "\(event) \(events)")
            }
            app.terminate()
        }
        for delay in [0.15, 0.6] {
            launch(hidden: true, takeover: delay, profile: "rts")
            point(0.32, 0.45).press(forDuration: 0.9, thenDragTo: point(0.5, 0.65))
            let events = trace()
            XCTAssertEqual(events["unlocked"], 1)
            XCTAssertEqual(events["rightDown"] ?? 0, delay < 0.35 ? 0 : 1)
            XCTAssertEqual(events["rightUp"] ?? 0, delay < 0.35 ? 0 : 1)
            XCTAssertNil(events["down"])
            XCTAssertNil(events["move"])
            point(0.32, 0.45).tap()
            XCTAssertEqual(trace()["up"], 1)
            app.terminate()
        }
    }

    func testTapPulseLetterboxAndKeyboardShortcut() {
        launch(hidden: true, profile: "novel", letterbox: true, chord: true)
        point(0.1, 0.42).tap()
        XCTAssertNil(trace()["down"])
        point(0.55, 0.54).doubleTap()
        let taps = trace()
        XCTAssertEqual(taps["down"], 2)
        XCTAssertEqual(taps["up"], 2)
        XCTAssertNil(taps["overlap"])
        XCTAssertGreaterThanOrEqual(taps["pulseMS"] ?? 0, 25)
        point(0.66, 0.57).press(forDuration: 0.08, thenDragTo: point(0.25, 0.55))
        let action = trace()
        XCTAssertEqual(action["chord"], 1)
        XCTAssertEqual(action["down"], 2)
        XCTAssertNil(action["wheel"])
        XCTAssertNil(action["extras"])
    }

    func testMacBarKeepsEscAndIconButtons() throws {
        var icons = [String: Data]()
        for language in ["zh-Hans", "en"] {
            launch(mac: true, language: language)
            let esc = app.buttons["session.bar.menu"]
            let fold = app.buttons["session.bar.fold"]
            XCTAssertTrue(esc.waitForExistence(timeout: 5))
            XCTAssertEqual(esc.label, language == "en" ? "Send Esc" : "发送 Esc 键")
            XCTAssertEqual(fold.label, language == "en" ? "Collapse Floating Bar" : "收起悬浮栏")
            // Compare the same idle state in both languages on the probe's solid background.
            Thread.sleep(forTimeInterval: 4)
            for id in ["fold", "keyboard", "pad", "layouts", "edit", "help", "menu"] {
                let button = app.buttons["session.bar." + id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertEqual(button.frame.size, CGSize(width: 44, height: 44), id)
                let pixels = try XCTUnwrap(button.screenshot().image.pngData())
                if let first = icons[id] { XCTAssertEqual(pixels, first, id) }
                icons[id] = pixels
            }
            // The first tap must both restore the bar and send a single key press.
            esc.tap()
            XCTAssertEqual(trace()["macKeyDown"], 1)
            XCTAssertEqual(trace()["macKeyUp"], 1)
            // Sample a different icon so the pressed button's animation cannot pass the test.
            let active = try XCTUnwrap(fold.screenshot().image.pngData())
            XCTAssertNotEqual(active, icons["fold"])
            Thread.sleep(forTimeInterval: 4)
            XCTAssertEqual(fold.screenshot().image.pngData(), icons["fold"])
            fold.tap()
            XCTAssertTrue(app.buttons["session.bar.keyboard"].waitForNonExistence(timeout: 3))
            XCTAssertEqual(fold.label, language == "en" ? "Expand Floating Bar" : "展开悬浮栏")
            esc.tap()
            XCTAssertEqual(trace()["macKeyDown"], 2)
            XCTAssertEqual(trace()["macKeyUp"], 2)
            app.terminate()
        }
    }

    func testMacBoxSelectionAndHover() {
        launch(mac: true, language: "zh-Hans")
        func select(_ style: String) {
            app.buttons["session.bar.layouts"].tap()
            app.buttons["触控方案"].tap()
            app.buttons["session.pointer." + style].tap()
            app.buttons["session.tuning.done"].tap()
            XCTAssertEqual(trace()["macPad"], 0)
        }
        select("rts")
        let start = point(0.32, 0.4), end = point(0.61, 0.65)
        start.press(forDuration: 0.06, thenDragTo: end)
        let box = trace()
        XCTAssertGreaterThan(box["macPoint"] ?? 0, 1)
        XCTAssertEqual(box["macDown"], 1)
        XCTAssertEqual(box["macButton"], 0)
        XCTAssertEqual(box["macUp"], 1)
        select("crpg")
        end.press(forDuration: 0.06, thenDragTo: start)
        let hover = trace()
        XCTAssertGreaterThan(hover["macPoint"] ?? 0, box["macPoint"] ?? 0)
        XCTAssertEqual(hover["macDown"], 1)
        app.pinch(withScale: 0.55, velocity: -1.1)
        let zoom = trace()
        XCTAssertLessThan(zoom["macScroll"] ?? 0, 0)
        XCTAssertNil(zoom["macKeyDown"])
        XCTAssertEqual(zoom["macDown"], 1)
        start.press(forDuration: 0.60)
        let menu = trace()
        XCTAssertEqual(menu["macButton"], 1)
        XCTAssertEqual(menu["macDown"], 2)
        XCTAssertEqual(menu["macUp"], 2)
        XCTAssertNil(menu["down"])
        XCTAssertNil(menu["pointer"])
    }

    func testMacProfileSwitchPracticeAndRelaunch() {
        launch(mac: true, language: "en")
        app.buttons["session.bar.layouts"].tap()
        app.buttons["Touch Profiles"].tap()
        app.buttons["session.pointer.novel"].tap()
        let trial = app.descendants(matching: .any)["session.pointer.trial"].firstMatch
        XCTAssertTrue(trial.waitForExistence(timeout: 4))
        XCTAssertTrue(trial.isHittable)
        let list = app.scrollViews.containing(.any, identifier: "session.pointer.trial").firstMatch
        XCTAssertTrue(list.frame.insetBy(dx: -1, dy: -1).contains(trial.frame), "Practice area clipped after selection")
        let from = trial.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.75))
        let y = trial.frame.minY
        from.press(forDuration: 0.08, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -50)))
        XCTAssertEqual(trial.frame.minY, y, accuracy: 3)
        XCTAssertEqual(trial.value as? String, "Wheel Up")
        XCTAssertNil(trace()["macScroll"])
        XCTAssertNil(trace()["macDown"])
        app.buttons["session.tuning.done"].tap()
        XCTAssertEqual(trace()["macPad"], 0)
        app.buttons["session.bar.help"].tap()
        let current = app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Swipe Up · Wheel Up"))
        XCTAssertTrue(current.firstMatch.waitForExistence(timeout: 4))
        app.alerts.buttons["Got It"].tap()
        point(0.36, 0.6).tap()
        XCTAssertEqual(trace()["macPoint"], 1)
        XCTAssertEqual(trace()["macDown"], 1)
        XCTAssertEqual(trace()["macUp"], 1)
        XCTAssertNil(trace()["down"])
        app.buttons["session.bar.fold"].tap()
        app.buttons["session.bar.pad"].tap()
        XCTAssertEqual(trace()["macPad"], 1)
        point(0.36, 0.52).tap()
        XCTAssertEqual(trace()["macDown"], 1)
        XCTAssertNil(trace()["down"])
        app.terminate()

        launch(mac: true, resume: true)
        app.buttons["session.bar.pad"].tap()
        point(0.41, 0.72).press(forDuration: 0.08, thenDragTo: point(0.4, 0.3))
        XCTAssertEqual(trace()["macScroll"], 1)
        XCTAssertNil(trace()["macDown"])
        XCTAssertNil(trace()["down"])
    }

    func testTakeoverWhilePressing() {
        for (mode, delay, expected) in [("touch", 0.09, 0), ("touch", 0.36, 1),
                                       ("absolute", 0.65, 1), ("direct", 0.10, 1)] {
            launch(mode: mode, hidden: true, takeover: delay)
            point(0.32, 0.45).press(forDuration: 1, thenDragTo: point(0.4, 0.6))
            let state = trace()
            XCTAssertEqual(state["unlocked"], 1)
            XCTAssertEqual(state["down"] ?? 0, expected, "\(mode) \(state)")
            XCTAssertEqual(state["up"] ?? 0, expected, "\(mode) \(state)")
            XCTAssertNil(state["move"])
            XCTAssertEqual(state["extras"], 1, "old contact leaked after unlocking")
            point(0.32, 0.45).tap()
            XCTAssertEqual(trace()["up"], expected + 1)
            app.terminate()
        }
    }

    func testExternalDisplayHandoff() {
        app.launchEnvironment["DECK_TEST_OUTPUT"] = "1"
        launch(hidden: true, profile: "rts")
        let completed = NSPredicate(format: "value CONTAINS %@", "outputDone=1")
        let done = expectation(for: completed, evaluatedWith: app.staticTexts["trace"])
        wait(for: [done], timeout: 12)
        let record = trace()
        for step in ["lateHold", "lateTrackpad", "holdRevoked", "tvTap", "tvHoldRevoked", "quickReturn",
                     "tapDown", "flushTap", "dropNow", "tvDrag", "tvDropNow", "sameLocal", "localDrop",
                     "focusDrop", "padDrop", "padLift", "holdShortcut", "releaseShortcut", "releaseLayout",
                     "lateLegacy", "legacyHold", "legacyDropNow", "legacyTap", "trackpadDown",
                     "layoutStillHeld", "layoutLift", "legacyDown", "legacyStillHeld", "legacyLift",
                     "twoTap", "dragOwner", "extraLift"] {
            XCTAssertEqual(record[step], 1, "\(step) \(record)")
        }
    }

    func testOwnershipAndCancellation() {
        launch(lifetime: true)
        XCTAssertEqual(trace()["geometry"], 1)
        XCTAssertEqual(trace()["lifetime"], 1)
        XCTAssertEqual(trace()["passive"], 1000)
        XCTAssertEqual(trace()["traversals"], 0)
    }

    func testMacOverlayAndLiveTuning() {
        launch(lifetime: true, mac: true)
        let pad = app.buttons["session.bar.pad"]
        XCTAssertTrue(pad.waitForExistence(timeout: 5))
        XCTAssertEqual(trace()["macPad"], 1)
        XCTAssertEqual(trace()["passive"], 1000)
        let result = trace()
        XCTAssertEqual(result["macResize"], 1, "\(result)")
        point(0.32, 0.42).tap()
        XCTAssertNil(trace()["down"])
        pad.tap()
        XCTAssertEqual(trace()["macPad"], 0)
        point(0.32, 0.42).tap()
        XCTAssertEqual(trace()["down"], 1)
        XCTAssertEqual(trace()["up"], 1)
        pad.tap()
        app.buttons["session.bar.layouts"].tap()
        app.buttons["右摇杆设置"].tap()
        let swipe = app.buttons["session.stick.swipe"]
        XCTAssertTrue(swipe.waitForExistence(timeout: 4))
        swipe.tap()
        let trial = app.descendants(matching: .any)["session.stick.trial"]
        let start = trial.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.65))
        let top = trial.frame.minY
        start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: 4, dy: -48)))
        XCTAssertEqual(trial.frame.minY, top, accuracy: 3, "the test area should own vertical drags")
        XCTAssertNil(trace()["macLook"])
        app.buttons["完成"].tap()
        point(0.56, 0.52).press(forDuration: 0.1, thenDragTo: point(0.82, 0.52))
        XCTAssertGreaterThan(trace()["macLook"] ?? 0, 0)
        XCTAssertEqual(trace()["down"], 1)
    }

    func testMacClientPromptLeavesButtonsAvailable() {
        launch(mac: true, clientPrompt: true)
        let note = app.buttons["session.bar.help"]
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["session.bar.pad"].exists)
        XCTAssertEqual(trace()["macPad"], 0)
        point(0.586, 0.638).tap()
        XCTAssertEqual(trace()["down"], 1)
        XCTAssertEqual(trace()["up"], 1)
        note.tap()
        let dismiss = app.alerts.buttons["知道了"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 3))
        dismiss.tap()
        XCTAssertTrue(note.waitForNonExistence(timeout: 3))
        app.buttons["session.bar.fold"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        XCTAssertEqual(trace()["down"], 1)
        for title in ["继续游戏", "请求退出"] {
            note.tap()
            let request = app.alerts.buttons["请求退出游戏…"]
            XCTAssertTrue(request.waitForExistence(timeout: 3))
            request.tap()
            let decision = app.alerts.buttons[title]
            XCTAssertTrue(decision.waitForExistence(timeout: 3))
            XCTAssertNil(trace()["macQuit"])
            decision.tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 3))
            if title == "继续游戏" { XCTAssertNil(trace()["macQuit"]) }
        }
        XCTAssertEqual(trace()["macQuit"], 1)
        XCTAssertEqual(trace()["down"], 1)
    }

    func testStaleControlsWindowAfterForcedLandscape() {
        app.launchEnvironment["DECK_TEST_VIEWPORT"] = "1"
        launch()
        XCTAssertEqual(trace()["stale"], 1)
        XCTAssertEqual(trace()["fitted"], 1)
        let size = app.frame.size
        for (dy, event) in [(CGFloat(80), "menuTap"), (size.height - 80, "padTap")] {
            point((size.width - 102) / size.width, dy / size.height).tap()
            XCTAssertEqual(trace()[event], 1)
        }
        XCTAssertNil(trace()["down"])
    }

    func testFullControllerAfterRotation() throws {
        launch(layout: "xbox")
        defer { XCUIDevice.shared.orientation = .landscapeLeft }
        let actions = ["LS", "RS", "LT", "LB", "RT", "RB", "D↑", "D←", "D→", "D↓",
                       "Y", "X", "B", "A", "L3", "R3", "View", "Menu"]
        for portrait in [false, true] {
            if portrait { XCUIDevice.shared.orientation = .portrait }
            let ready = NSPredicate(format: "identifier == 'trace' AND value CONTAINS %@", "padPortrait=\(portrait ? 1 : 0)")
            XCTAssertTrue(app.staticTexts.matching(ready).firstMatch.waitForExistence(timeout: 6))
            let size = app.frame.size
            XCTAssertEqual(size.height > size.width, portrait)
            var before = trace()
            XCTAssertEqual(before["padWidth"], Int(size.width.rounded()))
            XCTAssertEqual(before["padHeight"], Int(size.height.rounded()))
            XCTAssertEqual(before["padCount"], actions.count)
            for name in actions {
                let x = try XCTUnwrap(before["x." + name]), y = try XCTUnwrap(before["y." + name])
                let target = point(CGFloat(x) / size.width, CGFloat(y) / size.height)
                if name == "LS" || name == "RS" {
                    let end = target.withOffset(CGVector(dx: name == "LS" ? 48 : -48, dy: 0))
                    target.press(forDuration: 0.08, thenDragTo: end)
                } else {
                    target.tap()
                }
                let after = trace()
                let context = "\(name) at (\(x), \(y)) on \(size)"
                XCTAssertGreaterThan(after[name] ?? 0, before[name] ?? 0, context)
                XCTAssertEqual(after["released"], (before["released"] ?? 0) + 1, context)
                XCTAssertEqual(after["neutral"], 1, context)
                XCTAssertNil(after["contacts"], context)
                XCTAssertNil(after["down"], context)
                before = after
            }
        }
    }

    func testBuiltInKeyboard() throws {
        launch(layout: "keyboard")
        let size = app.frame.size
        let state = trace()
        XCTAssertEqual(state["padCount"], 14)
        func target(_ name: String) throws -> XCUICoordinate {
            let x = try XCTUnwrap(state["x." + name]), y = try XCTUnwrap(state["y." + name])
            return point(CGFloat(x) / size.width, CGFloat(y) / size.height)
        }
        let stick = try target("WASD")
        stick.press(forDuration: 0.08, thenDragTo: stick.withOffset(CGVector(dx: 48, dy: 0)))
        let keys = [32, 69, 82, 70, 16, 17, 81, 27, 9, 13]
        for key in keys { try target("key\(key)").tap() }
        for name in ["leftClick", "rightClick", "keyboard"] { try target(name).tap() }
        let end = trace()
        for key in [68] + keys {
            XCTAssertEqual(end["key\(key)+"], 1, "key \(key)")
            XCTAssertEqual(end["key\(key)-"], 1, "key \(key)")
        }
        for flag in [2, 4, 8, 16] { XCTAssertEqual(end["mouse\(flag)"], 1, "mouse \(flag)") }
        XCTAssertEqual(end["toggleKeyboard"], 1)
        XCTAssertNil(end["down"])
    }

    func testBuiltInControllerEdges() throws {
        for layout in ["xbox", "leftHanded", "middleSticks", "handheld", "retro", "racing", "small"] {
            launch(layout: layout)
            let size = app.frame.size
            var before = trace()
            var targets = ["LB", "RB", "A"]
            if !["racing", "small"].contains(layout) {
                let left = try XCTUnwrap(before["x.D←"]), right = try XCTUnwrap(before["x.D→"])
                XCTAssertLessThan(left, right, layout)
                targets += ["D←", "D→"]
            }
            if !["retro", "small"].contains(layout) { targets += ["LT", "RT"] }
            for name in targets {
                let x = try XCTUnwrap(before["x." + name]), y = try XCTUnwrap(before["y." + name])
                let w = try XCTUnwrap(before["w." + name]), h = try XCTUnwrap(before["h." + name])
                // Probe both ends of shoulders and upright pedals, well outside
                // the inscribed circle. Round controls get one off-centre tap.
                let offsets: [CGFloat] = w == h ? [0.25] : [-0.4, 0.4]
                for offset in offsets {
                    let px = CGFloat(x) + (w >= h ? CGFloat(w) * offset : 0)
                    let py = CGFloat(y) + (h > w ? CGFloat(h) * offset : 0)
                    point(px / size.width, py / size.height).tap()
                    let after = trace(), context = "\(layout) \(name) at (\(px), \(py))"
                    XCTAssertGreaterThan(after[name] ?? 0, before[name] ?? 0, context)
                    XCTAssertEqual(after["released"], (before["released"] ?? 0) + 1, context)
                    XCTAssertEqual(after["neutral"], 1, context)
                    XCTAssertNil(after["down"], context)
                    before = after
                }
            }
            app.terminate()
        }
    }

    func testTwoSeparateSticks() {
        launch()
        // The trigger is 102.4 pt wide. This spot is within its visible
        // end, but outside the old 32 pt circular window hit test.
        point(0.85, 0.38).withOffset(CGVector(dx: -42, dy: 0)).tap()
        XCTAssertGreaterThan(trace()["trigger"] ?? 0, 0)
        point(0.76, 0.70).press(forDuration: 0.1, thenDragTo: point(0.59, 0.70))
        let state = trace()
        XCTAssertGreaterThan(state["peak"] ?? 0, 32000)
        XCTAssertNil(state["left"])
        XCTAssertEqual(state["neutral"], 1)
        point(0.19, 0.70).press(forDuration: 0.1, thenDragTo: point(0.19, 0.45))
        let end = trace()
        XCTAssertGreaterThan(end["left"] ?? 0, 0)
        XCTAssertEqual(end["neutral"], 1)
        XCTAssertNil(end["extras"])
    }

    func testSwipeZoneRespectsButtonsAndStopsBeforeLift() {
        launch(swipe: true)
        point(0.85, 0.38).tap()
        let button = trace()
        XCTAssertGreaterThan(button["trigger"] ?? 0, 0)
        XCTAssertNil(button["right"])
        point(0.56, 0.52).tap()
        XCTAssertNil(trace()["right"])
        point(0.56, 0.52).press(forDuration: 0.08, thenDragTo: point(0.82, 0.52),
                               withVelocity: .fast, thenHoldForDuration: 0.3)
        let state = trace()
        XCTAssertGreaterThan(state["right"] ?? 0, 0)
        XCTAssertGreaterThan(state["rest"] ?? 0, 0)
        XCTAssertEqual(state["neutral"], 1)
        XCTAssertNil(state["contacts"])
        XCTAssertNil(state["pointer"])
    }
}
