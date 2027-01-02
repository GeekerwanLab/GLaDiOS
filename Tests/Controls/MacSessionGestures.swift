// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest

@MainActor final class MacSessionGestures: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "local.ideck.preview")

    private func start(_ scenario: String, portrait: Bool = false, system: String = "zh-Hans",
                       rotate: Bool = false, nearStick: Bool = false, recordRace: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(\(system))", "-AppleLocale", system == "en" ? "en_US" : "zh_CN",
                               "-BCDOrientation", portrait ? "portrait" : "landscape",
                               "-DeckMacSample", scenario, "-DeckNoPad", ["hud", "profiles", "recovery", "recoveryKeys", "direct", "xbox"].contains(scenario) ? "NO" : "YES"]
        // A guest does not inherit the presentation of the library window.
        app.launchArguments += ["-bcd.interface.arcade.dark", "NO"]
        if recordRace { app.launchArguments += ["-DeckRecordRace", "YES"] }
        if scenario == "edgeBar" {
            app.launchArguments += ["-bcdMenuButtonX", "0.5", "-bcdMenuButtonY", "0"]
        }
        if nearStick {
            app.launchArguments += ["-bcdMenuButtonX", "0.15", "-bcdMenuButtonY", "0.78"]
        }
        if rotate {
            XCUIDevice.shared.orientation = .portrait
            app.launchArguments += ["-BCDOrientationLock", "landscape"]
        }
        app.launch()
        if !rotate { XCUIDevice.shared.orientation = portrait ? .portrait : .landscapeLeft }
    }

    private func tap(_ id: String) {
        let button = app.buttons[id]
        XCTAssertTrue(button.waitForExistence(timeout: 7), "missing \(id)")
        if !button.isHittable { app.swipeUp() }
        button.tap()
    }

    private func guest(_ text: String = "Esc 0 · Tap 0 · Quit 0") {
        let view = app.staticTexts["mac.trace"]
        XCTAssertTrue(view.waitForExistence(timeout: 8))
        XCTAssertTrue(view.label.contains(text), view.label)
    }

    private func snapshot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @discardableResult
    private func button(_ id: String, _ title: String) -> XCUIElement {
        let item = app.buttons[id]
        XCTAssertTrue(item.waitForExistence(timeout: 8), id)
        XCTAssertTrue(item.label.contains(title), "\(id) has label \(item.label)")
        return item
    }

    private func returned() {
        let primary = app.buttons["spotlight.primary"].firstMatch
        XCTAssertTrue(primary.waitForExistence(timeout: 5))
        XCTAssertTrue(primary.isHittable)
        XCTAssertFalse(app.staticTexts["mac.trace"].exists)
    }

    // Select in the real language menu. No interface preference is passed
    // as a launch argument, so the next process must read the saved choice.
    private func selectLanguage(_ choice: String, system: String, expecting: String) throws {
        continueAfterFailure = false
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(\(system))", "-AppleLocale", system == "en" ? "en_US" : "zh_CN",
                               "-BCDOrientation", "portrait", "-BCDTab", "setup"]
        app.launch()
        let picker = app.buttons["settings.directory.language"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        picker.tap()
        let options = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", choice))
        XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 4))
        try XCTUnwrap(options.allElementsBoundByIndex.first(where: { $0.isHittable })).tap()
        let title = app.staticTexts[expecting]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
    }

    func testManualLanguageSurvivesRelaunch() throws {
        try selectLanguage("English", system: "zh-Hans", expecting: "Let's get you playing")
        start("cancel", system: "zh-Hans")
        button("start.cancel", "Cancel Launch").tap()
        returned()
        start("play", system: "zh-Hans")
        guest()
        button("session.bar.menu", "Game Menu").tap()
        button("menu.row.resume", "Resume Game").tap()
        guest()

        try selectLanguage("简体中文", system: "en", expecting: "开始畅玩")
        start("failure", portrait: true, system: "en")
        button("start.library", "返回游戏库").tap()
        returned()
        start("play", system: "en")
        guest()
        button("session.bar.menu", "游戏菜单").tap()
        button("menu.row.resume", "返回游戏").tap()
        guest()

        try selectLanguage("跟随系统", system: "en", expecting: "Let's get you playing")
        start("cancel", system: "en")
        button("start.cancel", "Cancel Launch").tap()
        returned()
    }

    // The preview applies the in-game landscape lock two seconds after launch.
    // A landscape window can still contain a portrait-sized progress view.
    private func checkTurn(_ scenario: String, system: String) {
        let en = system == "en", failed = scenario == "failure"
        start(scenario, portrait: true, system: system, rotate: true)
        let log = button("start.log", en ? "Live log" : "实时日志")
        let deadline = Date().addingTimeInterval(6)
        // The scene can report landscape while UIKit is still animating
        // its controls. Wait for the log to accept taps in that orientation.
        while Date() < deadline {
            let frame = app.frame
            if frame.width > frame.height && log.isHittable { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let screen = app.frame
        XCTAssertGreaterThan(screen.width, screen.height)
        let title = failed ? (en ? "Launch Stopped" : "启动中断") : (en ? "Enabling JIT" : "正在启用 JIT")
        let stage = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        // On iPad a portrait-held device can report the window and its elements
        // in portrait coordinates even though the app has switched to landscape.
        let window = app.windows.firstMatch.frame
        let logFrame = log.frame
        let sideways = window.height > window.width && logFrame.height > logFrame.width
        let bounds = sideways ? window : screen
        XCTAssertTrue(bounds.contains(logFrame), "Log button \(logFrame) outside \(bounds)")
        XCTAssertTrue(log.isHittable, "Log button still cannot receive a tap after rotation")
        XCTAssertTrue(stage.exists && bounds.contains(stage.frame))
        let back = failed ? button("start.library", en ? "Back to Library" : "返回游戏库") : nil
        if let back { XCTAssertTrue(bounds.contains(back.frame) && back.isHittable) }
        log.tap()
        let hide = button("start.log", en ? "Hide log" : "隐藏日志")
        let empty = app.staticTexts[en ? "No log entries yet." : "暂无日志"]
        XCTAssertTrue(empty.waitForExistence(timeout: 3))
        XCTAssertTrue(bounds.contains(empty.frame) && bounds.contains(stage.frame))
        // Check the two columns in the same coordinates as the controls.
        // An extra device rotation here would mask the original launch bug.
        if sideways {
            XCTAssertGreaterThan(stage.frame.height, stage.frame.width)
            XCTAssertGreaterThan(empty.frame.minY, stage.frame.maxY)
        } else {
            XCTAssertGreaterThan(empty.frame.minX, stage.frame.maxX)
        }
        XCTAssertTrue(bounds.contains(hide.frame) && hide.isHittable)
        XCTAssertFalse(app.buttons["start.cancel"].exists)
        if let back {
            XCTAssertTrue(bounds.contains(back.frame) && back.isHittable)
            XCTAssertFalse(back.frame.intersects(hide.frame))
            back.tap()
            returned()
        } else {
            XCTAssertFalse(app.buttons["start.library"].exists)
            hide.tap()
            XCTAssertTrue(empty.waitForNonExistence(timeout: 3))
        }
    }

    func testJITEnglishTurn() { checkTurn("jit", system: "en") }
    func testJITChineseTurn() { checkTurn("jit", system: "zh-Hans") }
    func testFailureEnglishTurn() { checkTurn("failure", system: "en") }
    func testFailureChineseTurn() { checkTurn("failure", system: "zh-Hans") }

    func testEnglishLaunchAndReturn() {
        start("resources", system: "en")
        let stop = button("start.cancel", "Cancel Launch")
        let progress = "Launch files 165 / 256 MiB · 32 MiB from Steam"
        XCTAssertTrue(app.staticTexts[progress].waitForExistence(timeout: 4))
        snapshot("resourcesEN")
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        returned()
        start("failure", system: "en")
        let back = button("start.library", "Back to Library")
        let failure = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "SampleDisplayInterface")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 3))
        XCTAssertTrue(failure.label.contains("unsupported macOS interface"), failure.label)
        XCTAssertTrue(back.isHittable)
        XCTAssertTrue(app.frame.contains(back.frame))
        snapshot("failureEN")
        button("start.log", "Live log").tap()
        let hide = button("start.log", "Hide log")
        XCTAssertTrue(back.isHittable && hide.isHittable)
        XCTAssertFalse(back.frame.intersects(hide.frame))
        XCTAssertTrue(app.frame.contains(back.frame))
        XCTAssertTrue(app.staticTexts["No log entries yet."].waitForExistence(timeout: 3))
        snapshot("failureLogEN")
        back.tap()
        returned()
    }

    func testRacingWheelReleasesOnHide() {
        start("xbox", recordRace: true)
        guest()
        func settings() {
            tap("session.bar.menu")
            tap("menu.tab.controls")
            let list = app.scrollViews.containing(.any, identifier: "menu.row.layout").firstMatch
            let button = app.buttons["session.race.settings"]
            XCTAssertTrue(button.waitForExistence(timeout: 4))
            for _ in 0..<4 {
                if button.isHittable && list.frame.intersection(app.frame).contains(button.frame) { break }
                let edge = list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.8))
                edge.press(forDuration: 0.08, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -list.frame.height * 0.52)),
                           withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            button.tap()
        }
        settings()
        tap("session.race.easy")
        snapshot("racingSettings")
        tap("menu.close")
        let trace = app.staticTexts["mac.trace"]
        func expect(_ value: String) {
            let event = expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: trace)
            wait(for: [event], timeout: 4)
        }
        expect("RT 255 LT 0 brake false overlap false")
        snapshot("racingEasy")
        let brake = app.descendants(matching: .any)["race.brake"].firstMatch
        XCTAssertTrue(brake.waitForExistence(timeout: 3))
        let center = brake.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: center.midX, dy: center.midY)).press(forDuration: 0.3)
        expect("RT 255 LT 0 brake true overlap false")
        tap("session.bar.pad")
        expect("RT 0 LT 0 brake true overlap false")
        tap("session.bar.pad")
        expect("RT 255 LT 0 brake true overlap false")
        settings()
        tap("session.race.standard")
        tap("menu.close")
        expect("RT 0 LT 0 brake true overlap false")
        guest()
    }

    func testXboxControlsAndHelp() {
        for language in ["zh-Hans", "en"] {
            let english = language == "en"
            start("xbox", system: language)
            guest()
            tap("session.bar.menu")
            tap("menu.tab.controls")
            let title = english ? "Xbox Controller Input" : "Xbox 手柄输入"
            let route = app.staticTexts[title]
            XCTAssertTrue(route.waitForExistence(timeout: 4))
            // Start in the margin. A flick on the layout button can
            // activate it, and compact screens may need a second scroll.
            let list = app.scrollViews.containing(.any, identifier: "menu.row.layout").firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 4))
            for _ in 0..<4 {
                if route.frame.maxY <= list.frame.intersection(app.frame).maxY - 24 { break }
                let edge = list.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.85))
                edge.press(forDuration: 0.08, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -list.frame.height * 0.65)),
                           withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(list.frame.intersection(app.frame).contains(route.frame), "Input label \(route.frame), list \(list.frame)")
            snapshot("xboxControls" + language)
            tap("menu.tab.tools")
            tap("menu.row.help")
            let hint = english ? "share one Xbox controller" : "共用一个 Xbox 手柄"
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", hint)).firstMatch.waitForExistence(timeout: 4))
            snapshot("xboxHelp" + language)
            tap("menu.close")
            guest()
            tap("session.bar.menu")
            tap("menu.row.quit")
            tap("menu.confirm.quit")
            returned()
        }
    }

    func testEnglishMenuAndHUD() {
        start("steam", portrait: true, system: "en")
        guest()
        button("session.bar.menu", "Game Menu").tap()
        button("menu.row.resume", "Resume Game")
        button("menu.row.escape", "Send Esc")
        button("menu.row.keyboard", "Show Keyboard")
        snapshot("gameEN")
        button("menu.tab.controls", "Controls").tap()
        button("menu.row.deckBar", "Show Floating Bar")
        let layout = button("menu.row.layout", "Choose Layout")
        XCTAssertTrue(app.staticTexts["Change this in Game Options › Settings › Controls."].waitForExistence(timeout: 3))
        snapshot("controlsEN")
        layout.tap()
        button("menu.row.controller", "Full Controller")
        button("menu.row.keyboard", "Keyboard & Mouse").tap()
        button("menu.tab.display", "Display").tap()
        button("menu.row.hud.2", "Performance HUD").tap()
        button("menu.row.moveHUD", "Move Performance HUD")
        XCTAssertTrue(app.staticTexts["Change the rendering resolution in the game’s own settings."].waitForExistence(timeout: 3))
        snapshot("displayEN")
        button("menu.tab.tools", "Tools").tap()
        button("menu.row.log", "View Live Log").tap()
        XCTAssertTrue(app.staticTexts["Live Log"].waitForExistence(timeout: 3))
        snapshot("logsEN")
        tap("menu.back")
        button("menu.row.help", "Mac Game Help").tap()
        snapshot("helpEN")
        tap("menu.back")
        tap("menu.close")
        guest()
        let hud = app.descendants(matching: .any)["mac.hud"].firstMatch
        XCTAssertTrue(hud.waitForExistence(timeout: 4))
        XCTAssertTrue(hud.label.contains("Cool"), hud.label)
        snapshot("hudEN")
    }

    private func chooseLayoutWithProfileOpen(_ system: String) {
        start("steam", portrait: true, system: system)
        guest()
        tap("session.bar.menu")
        tap("menu.tab.controls")
        tap("menu.row.layout")
        tap("session.pointer.settings")
        XCTAssertTrue(app.buttons["session.pointer.novel"].waitForExistence(timeout: 4))
        let choice = app.buttons["menu.row.arrows"]
        if !choice.isHittable { app.swipeDown() }
        choice.tap()
        XCTAssertTrue(app.buttons["menu.row.layout"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["menu.back"].exists)
        tap("menu.close")
        guest()
    }

    func testLayoutWithProfileOpenChinese() { chooseLayoutWithProfileOpen("zh-Hans") }
    func testLayoutWithProfileOpenEnglish() { chooseLayoutWithProfileOpen("en") }

    func testCancelBeforeJIT() {
        start("cancel")
        button("start.cancel", "取消启动").tap()
        XCTAssertTrue(app.buttons["start.cancel"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
        returned()
    }

    func testFailureStaysVisibleUntilDismissed() {
        start("failure")
        let back = button("start.library", "返回游戏库")
        snapshot("failure")
        button("start.log", "实时日志").tap()
        XCTAssertTrue(app.staticTexts["暂无日志"].waitForExistence(timeout: 3))
        button("start.log", "隐藏日志").tap()
        XCTAssertFalse(app.buttons["start.cancel"].exists)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        returned()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
    }

    func testWaitingForFirstWindow() {
        start("delayed")
        button("start.cancel", "请求退出游戏").tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 4))
        app.alerts.buttons["继续等待"].tap()
        button("start.log", "实时日志").tap()
        button("start.log", "隐藏日志").tap()
        button("start.cancel", "请求退出游戏").tap()
        XCTAssertTrue(app.alerts.buttons["请求退出"].waitForExistence(timeout: 4))
        app.alerts.buttons["请求退出"].tap()
        button("start.library", "返回游戏库").tap()
        returned()
    }

    func testWaitingAfterLandscapeLock() {
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { app.terminate(); device.orientation = .portrait }
        start("turnWaiting", portrait: true)
        let quit = button("start.cancel", "请求退出游戏")
        func checkControls() {
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            let log = button("start.log", "实时日志")
            XCTAssertTrue(app.frame.contains(log.frame) && app.frame.contains(quit.frame))
            XCTAssertTrue(log.isHittable && quit.isHittable)
            XCTAssertFalse(log.frame.intersects(quit.frame))
            log.tap()
            XCTAssertTrue(app.staticTexts["暂无日志"].waitForExistence(timeout: 3))
            button("start.log", "隐藏日志").tap()
        }
        let landscape = app.windows.matching(NSPredicate(format: "identifier IN %@", ["mac.wait.right", "mac.wait.left"])).firstMatch
        XCTAssertTrue(landscape.waitForExistence(timeout: 5))
        checkControls()
        snapshot("autoLandscape")
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.windows["mac.wait.right"].waitForExistence(timeout: 5))
        checkControls()
        device.orientation = .landscapeRight
        XCTAssertTrue(app.windows["mac.wait.left"].waitForExistence(timeout: 5))
        checkControls()
        snapshot("otherLandscape")
        quit.tap()
        XCTAssertTrue(app.alerts.buttons["继续等待"].waitForExistence(timeout: 3))
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.windows["mac.wait.right"].waitForExistence(timeout: 5))
        app.alerts.buttons["继续等待"].tap()
        button("start.cancel", "请求退出游戏").tap()
        app.alerts.buttons["请求退出"].tap()
        XCTAssertTrue(app.windows["mac.wait.sent"].waitForExistence(timeout: 5))
        XCTAssertTrue(quit.waitForNonExistence(timeout: 3))
        button("start.log", "实时日志").tap()
        XCTAssertFalse(quit.exists || app.alerts.firstMatch.exists)
    }

    func testWaitingWithoutQuitDelegate() {
        start("noDelegate", system: "en")
        _ = button("start.log", "Live log")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Still waiting")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["start.cancel"].exists)
    }

    func testIPadToolbarClearsTheTopEdge() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        start("edgeBar", system: "en")
        guest()
        try XCTSkipUnless(app.frame.width >= 720 && app.frame.height >= 360)
        let menu = app.buttons["session.bar.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        let frame = menu.frame
        XCTAssertGreaterThanOrEqual(frame.minY - app.frame.minY, 32)
        XCTAssertEqual(frame.height, 44, accuracy: 1)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let center = origin.withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
        center.tap()
        tap("menu.row.resume")
        guest()
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        // The former toolbar position must not keep an invisible touch target.
        origin.withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: 24)).tap()
        guest("Esc 0 · Tap 1 · Quit 0")
    }

    func testFloatingBarDistinguishesPressFromDrag() {
        start("play")
        guest()
        let menu = app.buttons["session.bar.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        let original = menu.frame
        let sign: CGFloat = original.midX > app.frame.midX ? -1 : 1
        func move(_ button: XCUIElement, _ distance: CGFloat) {
            let frame = button.frame
            let point = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
            point.press(forDuration: 0.03, thenDragTo: point.withOffset(CGVector(dx: distance, dy: 0)),
                        withVelocity: 90, thenHoldForDuration: 0.01)
        }
        func settled(at expected: CGFloat) {
            // The release animation can still be restoring the button scale.
            let deadline = Date(timeIntervalSinceNow: 2)
            while abs(menu.frame.midX - expected) > 2 && Date() < deadline {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
            }
            XCTAssertEqual(menu.frame.midX, expected, accuracy: 2)
        }
        // The endpoint remains well inside this button. The same gesture
        // over a longer distance should move the bar without invoking it.
        move(menu, sign * 12)
        XCTAssertTrue(app.buttons["menu.row.resume"].waitForExistence(timeout: 3))
        tap("menu.close")
        XCTAssertTrue(menu.waitForExistence(timeout: 3))
        XCTAssertEqual(menu.frame.midX, original.midX, accuracy: 1)
        move(menu, sign * 60)
        XCTAssertFalse(app.buttons["menu.row.resume"].exists)
        settled(at: original.midX + sign * 60)
        move(menu, -sign * 60)
        settled(at: original.midX)
        guest()
    }

    func testFloatingBarExpandsWithControllerVisible() {
        start("profiles")
        guest()
        let fold = app.buttons["session.bar.fold"]
        XCTAssertTrue(fold.waitForExistence(timeout: 4))
        let point = fold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        point.press(forDuration: 0.03, thenDragTo: point.withOffset(CGVector(dx: 12, dy: 0)),
                    withVelocity: 90, thenHoldForDuration: 0.01)
        XCTAssertTrue(app.buttons["session.bar.keyboard"].waitForExistence(timeout: 3))
        tap("session.bar.menu")
        tap("menu.close")
        guest()
    }

    func testMenuIsNotEscape() {
        start("flow")
        guest()
        tap("session.bar.menu")
        XCTAssertTrue(app.buttons["menu.row.resume"].waitForExistence(timeout: 2))
        snapshot("game")
        tap("menu.row.resume")
        guest()
        tap("session.bar.menu")
        tap("menu.row.escape")
        guest("Esc 1 · Tap 0 · Quit 0")
        tap("session.bar.fold")
        snapshot("expandedBar")
        tap("session.bar.escape")
        guest("Esc 2 · Tap 0 · Quit 0")
    }
    private func directSwitch(_ locale: String) {
        let en = locale == "en"
        start("direct", system: locale)
        guest()
        let pad = button("session.bar.pad", en ? "Switch to Touch" : "切到触控")
        let fold = app.buttons["session.bar.fold"]
        let menu = app.buttons["session.bar.menu"]
        XCTAssertTrue(pad.isHittable && fold.isHittable && menu.isHittable)
        XCTAssertFalse(app.buttons["session.bar.edit"].exists)
        let spot = app.coordinate(withNormalizedOffset: CGVector(dx: 0.176, dy: 0.336))
        spot.tap()
        guest()
        snapshot("controllerSwitch" + locale)
        pad.tap()
        button("session.bar.pad", en ? "Switch to Controller" : "切回虚拟手柄")
        guest()
        menu.tap()
        tap("menu.tab.tools")
        tap("menu.row.help")
        let hint = en ? "The controller is hidden. Tap the controller icon" : "手柄已隐藏。点悬浮栏的手柄图标"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", hint)).firstMatch.waitForExistence(timeout: 4))
        tap("menu.close")
        guest()
        spot.tap()
        guest("Esc 0 · Tap 1 · Quit 0")
        pad.tap()
        button("session.bar.pad", en ? "Switch to Touch" : "切到触控")
        spot.tap()
        guest("Esc 0 · Tap 1 · Quit 0")
        fold.tap()
        XCTAssertTrue(app.buttons["session.bar.edit"].waitForExistence(timeout: 3))
        fold.tap()
        XCTAssertTrue(app.buttons["session.bar.edit"].waitForNonExistence(timeout: 3))
        menu.tap()
        tap("menu.row.resume")
        guest("Esc 0 · Tap 1 · Quit 0")
    }
    func testPadToggleKeepsTheAvoidedBarInPlace() {
        start("direct", system: "en", nearStick: true)
        guest()
        let pad = button("session.bar.pad", "Switch to Touch")
        let before = pad.frame
        // A coordinate relative to the moving button would hide this bug.
        let spot = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: before.midX - app.frame.minX, dy: before.midY - app.frame.minY))
        spot.tap()
        let restore = button("session.bar.pad", "Switch to Controller").frame
        guest()
        spot.tap()
        guest()
        button("session.bar.pad", "Switch to Touch")
        XCTAssertEqual(restore.midX, before.midX, accuracy: 1)
        XCTAssertEqual(restore.midY, before.midY, accuracy: 1)
    }

    func testDirectSwitchEN() { directSwitch("en") }
    func testDirectSwitchZH() { directSwitch("zh-Hans") }

    func testControlAndHUD() {
        start("steam", portrait: true)
        guest()
        XCTAssertTrue(app.buttons["session.bar.help"].exists)
        tap("session.bar.menu")
        tap("menu.tab.controls")
        snapshot("controls")
        tap("menu.row.pad")
        tap("menu.row.layout")
        tap("menu.row.keyboard")
        tap("menu.tab.display")
        tap("menu.row.hud.2")
        snapshot("display")
        tap("menu.tab.tools")
        tap("menu.row.showLog")
        tap("menu.row.log")
        snapshot("logs")
        tap("menu.back")
        tap("menu.close")
        guest()
        snapshot("hud")
        tap("session.bar.menu")
        tap("menu.tab.controls")
        tap("menu.row.deckBar")
        tap("menu.close")
        XCTAssertTrue(app.buttons["session.bar.menu"].waitForNonExistence(timeout: 3))
        guest()
    }

    func testSpatialWithoutHUDAndAcrossLanguages() {
        // A simulated guest has no presentable Metal surface. Never label
        // the saved request as active just because the switch is on.
        start("steam", system: "en")
        guest()
        tap("session.bar.menu")
        tap("menu.tab.display")
        let row = button("menu.row.deckMacSpatial", "MetalFX Spatial Upscaling")
        let waiting = app.staticTexts["Waiting for a Metal frame to upscale."]
        if !waiting.exists { row.tap() }
        XCTAssertTrue(waiting.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["menu.row.moveHUD"].exists)
        snapshot("spatialEN")
        app.terminate()
        start("steam", portrait: true)
        guest()
        tap("session.bar.menu")
        tap("menu.tab.display")
        let saved = button("menu.row.deckMacSpatial", "MetalFX 空域超分")
        XCTAssertTrue(app.staticTexts["等待游戏输出可放大的 Metal 画面。"].waitForExistence(timeout: 4))
        snapshot("spatialZH")
        saved.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "最大 2 倍")).firstMatch
            .waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["menu.row.moveHUD"].exists)
    }

    private func checkLogPause(system: String) {
        let english = system == "en"
        let off = english ? "Off" : "已关闭"
        let on = english ? "Enabled" : "已开启"
        start("play", system: system)
        guest()
        tap("session.bar.menu")
        tap("menu.tab.tools")
        tap("menu.row.log")
        let row = button("menu.row.pauseLog", english ? "Pause Log View" : "暂停日志显示")
        func check(_ value: String) {
            XCTAssertTrue(row.isHittable)
            XCTAssertEqual(row.value as? String, value)
        }
        check(off)
        row.tap()
        check(on)
        row.tap()
        check(off)
        row.tap()
        check(on)
        tap("menu.back")
        tap("menu.row.log")
        check(off)
        row.tap()
        check(on)
        tap("menu.close")
        guest()
        tap("session.bar.menu")
        tap("menu.tab.tools")
        tap("menu.row.log")
        check(off)
        tap("menu.close")
        guest()
    }

    func testLogPauseEnglish() { checkLogPause(system: "en") }
    func testLogPauseChinese() { checkLogPause(system: "zh-Hans") }

    func testConfirmedQuit() {
        start("play")
        guest()
        tap("session.bar.menu")
        tap("menu.row.quit")
        snapshot("quit")
        tap("menu.confirm.cancel")
        tap("menu.close")
        guest()
        tap("session.bar.menu")
        tap("menu.row.quit")
        tap("menu.confirm.quit")
        guest("Esc 0 · Tap 0 · Quit 1")
        XCTAssertFalse(app.staticTexts["mac.quit.declined"].exists)
    }

    private func checkDeclinedQuit(system: String) {
        start("declineQuit", system: system)
        guest()
        tap("session.bar.menu")
        tap("menu.row.quit")
        tap("menu.confirm.quit")
        let note = app.staticTexts["mac.quit.declined"]
        XCTAssertTrue(note.waitForExistence(timeout: 3))
        let expected = system == "en" ? "The game declined to quit" : "游戏取消了退出请求"
        XCTAssertTrue(note.label.contains(expected), note.label)
        snapshot("declined-" + system)
        let frame = note.frame
        XCTAssertTrue(app.frame.contains(frame))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
        guest("Esc 0 · Tap 1 · Quit 1")
        XCTAssertTrue(note.waitForNonExistence(timeout: 7))
        guest("Esc 0 · Tap 1 · Quit 1")
    }

    func testDeclinedQuitChinese() { checkDeclinedQuit(system: "zh-Hans") }
    func testDeclinedQuitEnglish() { checkDeclinedQuit(system: "en") }

    func testControllerCanRestoreHiddenBar() {
        start("controller", portrait: true)
        guest()
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        let restore = button("menu.row.deckBar", "显示游戏悬浮栏")
        snapshot("restoreBar")
        restore.tap()
        XCTAssertTrue(restore.waitForNonExistence(timeout: 3))
        tap("menu.tab.controls")
        // The regular switch remains available after the shortcut disappears.
        tap("menu.row.deckBar")
        tap("menu.row.deckBar")
        tap("menu.close")
        XCTAssertTrue(app.buttons["session.bar.menu"].waitForExistence(timeout: 3))
        guest()
    }

    private func recoverBar(_ scenario: String) {
        // Mount the chosen controls before opening the menu. Switching
        // layouts while hidden would not exercise the key view's setup.
        start(scenario, system: "en")
        guest()
        tap("session.bar.menu")
        tap("menu.tab.controls")
        tap("menu.row.pad")
        tap("menu.row.deckBar")
        tap("menu.close")
        XCTAssertTrue(app.buttons["menu.close"].waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        let picture = app.staticTexts["mac.trace"]
        // A slow, tiny rotation keeps both fingers within long-press slop.
        picture.rotate(0.035, withVelocity: 0.032)
        tap("menu.row.resume")
        guest()
        // An ordinary tap in that same spot must still reach the game.
        picture.tap()
        guest("Esc 0 · Tap 1 · Quit 0")
    }

    func testHiddenBarAfterController() { recoverBar("recovery") }
    func testHiddenBarAfterKeyboard() { recoverBar("recoveryKeys") }

    func testHiddenBarKeepsClientNoticeWithoutBlockingTheGame() {
        for system in ["zh-Hans", "en"] {
            checkHiddenBarNotice(system: system)
        }
    }

    private func checkHiddenBarNotice(system: String) {
        start("notice", system: system)
        guest()
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        tap("session.bar.help")
        let fallback = system == "en" ? "Show Virtual Controller under Controls" : "在「操控」里切换「显示虚拟手柄」"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fallback)).firstMatch.waitForExistence(timeout: 4))
        tap("menu.back")
        tap("menu.close")
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        XCTAssertFalse(app.buttons["session.bar.help"].exists)
        guest()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6)).tap()
        guest("Esc 0 · Tap 1 · Quit 0")
    }

    func testDetailedHUDAndToolbarDoNotOverlap() {
        start("hud", portrait: true)
        guest()
        tap("session.bar.menu")
        tap("menu.tab.display")
        tap("menu.row.hud.4")
        tap("menu.close")
        let bar = app.buttons["session.bar.menu"]
        let hud = app.descendants(matching: .any)["mac.hud"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        XCTAssertTrue(hud.waitForExistence(timeout: 4))
        let separated = NSPredicate { _, _ in !bar.frame.intersects(hud.frame) }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: separated, object: hud)], timeout: 3), .completed)
        snapshot("clear")
        tap("session.bar.menu")
        tap("menu.tab.display")
        tap("menu.row.hud.off")
        tap("menu.close")
        XCTAssertTrue(hud.waitForNonExistence(timeout: 3))
        guest()
    }

    func testExpandedLayoutsAndDismissalDoNotSendMouseEvents() {
        start("play")
        guest()
        tap("session.bar.fold")
        tap("session.bar.layouts")
        tap("menu.row.arrows")
        tap("menu.close")
        guest()
        tap("session.bar.menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.4)).tap()
        XCTAssertTrue(app.buttons["menu.row.resume"].waitForNonExistence(timeout: 3))
        guest()
    }

    // A sliver of the practice area is already hittable on small screens.
    // Scroll outside its gesture surface until the entire drag fits.
    private func revealPracticeArea(_ trial: XCUIElement) {
        let list = app.scrollViews.containing(.any, identifier: "session.pointer.trial").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 4))
        for _ in 0..<5 {
            let bounds = list.frame.intersection(app.frame).insetBy(dx: 0, dy: 8)
            let frame = trial.frame
            let start = frame.minY + 0.76 * frame.height
            if start <= bounds.maxY && start - 48 >= bounds.minY && trial.isHittable { return }
            let up = frame.midY > bounds.midY
            let amount = min(bounds.height * 0.6, abs(frame.midY - bounds.midY) + 10)
            let edge = list.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: up ? 0.83 : 0.17))
            edge.press(forDuration: 0.08, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: up ? -amount : amount)),
                       withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Practice area is clipped. Area \(trial.frame), list \(list.frame)")
    }

    private func checkTouchProfiles(system: String, fromGrid: Bool) {
        let english = system == "en"
        start("profiles", portrait: !fromGrid, system: system)
        guest()
        if fromGrid {
            tap("session.bar.fold")
            tap("session.bar.layouts")
        } else {
            tap("session.bar.menu")
            tap("menu.tab.controls")
        }
        let disclosure = button("session.pointer.settings", english ? "Touch Profiles" : "触控方案")
        disclosure.tap()
        tap("session.pointer.novel")
        XCTAssertFalse(app.switches["session.pointer.keep"].exists)
        let trial = app.descendants(matching: .any)["session.pointer.trial"].firstMatch
        XCTAssertTrue(trial.waitForExistence(timeout: 5))
        revealPracticeArea(trial)
        let startPoint = trial.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.76))
        startPoint.press(forDuration: 0.07, thenDragTo: startPoint.withOffset(CGVector(dx: 0, dy: -48)))
        XCTAssertEqual(trial.value as? String, english ? "Wheel Up" : "滚轮向上")
        snapshot(english ? "touchPracticeEN" : "touchPracticeZH")
        tap("menu.close")
        guest()
        if fromGrid { tap("session.bar.fold") }
        let pad = button("session.bar.pad", english ? "Switch to Controller" : "切回虚拟手柄")
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        center.tap()
        guest("Esc 0 · Tap 1 · Quit 0")
        center.press(forDuration: 0.07, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -64)))
        guest("Esc 0 · Tap 1 · Quit 0 · Wheel 1")
        pad.tap()
        button("session.bar.pad", english ? "Switch to Touch" : "切到触控")
        center.tap()
        guest("Esc 0 · Tap 1 · Quit 0 · Wheel 1")
        tap("session.bar.menu")
        tap("menu.tab.tools")
        tap("menu.row.help")
        let binding = english ? "Swipe Up · Wheel Up" : "上划 · 滚轮向上"
        let hint = english ? "Tap the hand icon on the floating bar" : "点悬浮栏的手指图标"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", hint)).firstMatch.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts[binding].firstMatch.waitForExistence(timeout: 5))
        snapshot(english ? "touchHelpEN" : "touchHelpZH")
        tap("menu.close")
        guest("Esc 0 · Tap 1 · Quit 0 · Wheel 1")
    }

    func testTouchProfilesFromControls() { checkTouchProfiles(system: "zh-Hans", fromGrid: false) }
    func testTouchProfilesFromGrid() { checkTouchProfiles(system: "en", fromGrid: true) }

    private func checkCRPG(system: String) {
        let english = system == "en"
        start("profiles", portrait: !english, system: system)
        guest()
        tap("session.bar.menu")
        tap("menu.tab.controls")
        tap("session.pointer.settings")
        tap("session.pointer.crpg")
        let confirm = app.buttons["session.crpg.confirm"]
        XCTAssertFalse(confirm.exists)
        tap("menu.close")
        guest()
        button("session.crpg.highlight", english ? "Reveal" : "高亮")
        button("session.crpg.more", english ? "More" : "更多").tap()
        let party = button("session.crpg.party", english ? "Party" : "队伍")
        button("session.crpg.turn", english ? "Hold Space" : "长按空格")
        snapshot("crpg-" + system)
        party.tap()
        XCTAssertTrue(party.waitForNonExistence(timeout: 3))
        XCTAssertTrue(confirm.isHittable)
        button("session.crpg.more", english ? "More" : "更多")
        tap("session.bar.menu")
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3))
        tap("menu.tab.tools")
        tap("menu.row.help")
        let hint = english ? "Drag from Confirm" : "从「确认」键滑动"
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", hint))
            .firstMatch.waitForExistence(timeout: 5))
        tap("menu.close")
        guest()
        button("session.crpg.confirm", english ? "Confirm" : "确认").tap()
        guest("Esc 0 · Tap 1 · Quit 0")
        tap("session.bar.pad")
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 3))
        guest("Esc 0 · Tap 1 · Quit 0")
    }

    func testCRPGEnglish() { checkCRPG(system: "en") }
    func testCRPGChinese() { checkCRPG(system: "zh-Hans") }

    func testNoQuitSupport() {
        start("noquit")
        guest()
        tap("session.bar.menu")
        XCTAssertTrue(app.buttons["menu.row.resume"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["menu.row.quit"].exists)
        tap("menu.close")
        guest()
    }
}
