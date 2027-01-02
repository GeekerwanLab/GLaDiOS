// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest

/// Only the offline app installed by language.py on the selected simulator.
@MainActor final class LanguageMenu: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "local.ideck.preview")

    private func launch(_ system: String, settings: Bool = false, game: Bool = false,
                        portrait: Bool = false, cloud: String? = nil) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(\(system))", "-AppleLocale", system == "en" ? "en_US" : "zh_CN",
                               "-BCDOrientation", game ? "device" : (settings && !portrait ? "landscape" : "portrait"),
                               "-BCDTab", settings || game ? "home" : "setup"]
        if settings { app.launchArguments += ["-DeckSettings", "YES"] }
        if game { app.launchArguments += ["-DeckOpenID", "steam.2358720"] }
        if let cloud { app.launchArguments += ["-DeckFactSample", "cloud-" + cloud] }
        app.launch()
        if game {
            // On a cold iPad launch the restored scene can still be landscape
            // even when the sensor is portrait. Check the real app window
            // before testing the first turn with the keyboard open.
            if app.frame.width > app.frame.height {
                XCUIDevice.shared.orientation = .landscapeRight
                XCUIDevice.shared.orientation = .portrait
            }
            expectOrientation(landscape: false)
        }
    }

    private func elements(_ title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
    }

    private func expect(_ title: String) {
        XCTAssertTrue(elements(title).firstMatch.waitForExistence(timeout: 25), title)
    }

    private func captureScreen(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    private func select(_ language: String, from label: String, capture: String) {
        let button = app.buttons["settings.directory.language"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 25))
        XCTAssertEqual(button.label, label)
        XCTAssertTrue(button.isHittable)
        button.tap()
        expect(language)
        captureScreen(capture)

        let follow = label == "Language" ? "Follow System" : "跟随系统"
        var selected: XCUIElement?
        for choice in [follow, "简体中文", "English"] {
            // The current value behind the menu can share the option's label.
            let matches = elements(choice).allElementsBoundByIndex
            guard let option = matches.first(where: { $0.isHittable }) else {
                XCTFail("Missing or covered language option \(choice)")
                return
            }
            if choice == language { selected = option }
        }
        guard let selected else { XCTFail("Unknown language \(language)"); return }
        selected.tap()
    }

    func testWelcomeActionsDoNotRequireScrolling() {
        continueAfterFailure = false
        for system in ["zh-Hans", "en"] {
            for advance in [true, false] {
                launch(system)
                let chinese = system == "zh-Hans"
                expect(chinese ? "开始畅玩" : "Let's get you playing")
                let begin = app.buttons["setup.begin"].firstMatch
                let skip = app.buttons["setup.skip"].firstMatch
                for control in [begin, skip] {
                    XCTAssertTrue(control.isHittable)
                    XCTAssertTrue(app.frame.contains(control.frame))
                    XCTAssertGreaterThanOrEqual(control.frame.height, 44)
                }
                XCTAssertFalse(begin.frame.intersects(skip.frame))
                if advance {
                    begin.tap()
                    expect(chinese ? "本地连接" : "Local connection")
                } else {
                    skip.tap()
                    expect(chinese ? "准备就绪" : "Ready to play")
                }
            }
        }
        app.terminate()
    }

    private func button(_ id: String) -> XCUIElement {
        let item = app.buttons[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 15), id)
        XCTAssertTrue(item.isHittable, id)
        return item
    }

    private func search(_ id: String, _ term: String) {
        let field = app.textFields[id].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), id)
        field.tap()
        field.typeText(term)
    }

    private func expectOrientation(landscape: Bool) {
        let rotated = NSPredicate { [app] _, _ in
            let frame = app.frame
            return !frame.isEmpty && (landscape ? frame.width > frame.height : frame.height > frame.width)
        }
        let orientationChanged = XCTNSPredicateExpectation(predicate: rotated, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [orientationChanged], timeout: 10), .completed)
    }

    /// Changing between the bottom sheet and side panel recreates the
    /// search field. The user's draft and results should survive both ways.
    private func rotateSearch(_ orientation: UIDeviceOrientation, editing: Bool = true) {
        XCUIDevice.shared.orientation = orientation
        expectOrientation(landscape: orientation.isLandscape)
        XCTAssertTrue(app.buttons["game.panel.row.find.fps"].firstMatch.waitForExistence(timeout: 10))
        let field = app.textFields["game.panel.lookup"].firstMatch
        XCTAssertEqual(field.value as? String, "fps")
        guard editing else {
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            return
        }
        // Keep the keyboard usable through the transition without another tap.
        field.typeText("x")
        XCTAssertEqual(field.value as? String, "fpsx")
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(field.value as? String, "fps")
        let result = button("game.panel.row.find.fps")
        let keyboard = app.keyboards.firstMatch
        if orientation.isLandscape && keyboard.exists {
            // A text field can keep accepting keys while its first result
            // is obscured on a 375-point-high display.
            XCTAssertLessThanOrEqual(result.frame.maxY, keyboard.frame.minY)
        }
    }

    func testUninstallOnGamePage() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        for language in ["zh-Hans", "en"] {
            launch(language, game: true)
            let chinese = language == "zh-Hans"
            for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
                XCUIDevice.shared.orientation = orientation
                expectOrientation(landscape: orientation.isLandscape)
                let uninstall = button("detail.uninstall")
                XCTAssertEqual(uninstall.label, chinese ? "卸载" : "Uninstall")
                XCTAssertTrue(app.frame.contains(uninstall.frame))
                XCTAssertGreaterThanOrEqual(uninstall.frame.height, 44)
                XCTAssertLessThanOrEqual(button("detail.favorite").frame.maxX, uninstall.frame.minX)
                XCTAssertLessThanOrEqual(uninstall.frame.maxY, button("game.main").frame.minY)
                captureScreen("Game page \(language) \(orientation.rawValue)")
                uninstall.tap()
                expect(chinese ? "卸载《黑神话：悟空》？" : "Uninstall Black Myth: Wukong?")
                captureScreen("Confirm uninstall \(language) \(orientation.rawValue)")
                button(chinese ? "取消" : "Cancel").tap()
                XCTAssertTrue(button("detail.uninstall").isHittable)
            }
        }
    }

    func testLibraryBatteryNotifications() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        for language in ["zh-Hans", "en"] {
            app.launchArguments = ["-GLaDiOS.interfaceLanguage", language, "-BCDTab", "library",
                                   "-BCDOrientation", "device", "-DeckBatteryTest", "charging"]
            app.launch()
            expectOrientation(landscape: true)
            let search = button("deck.search")
            let battery = app.descendants(matching: .any)["deck.battery"].firstMatch
            // The compact header intentionally omits the system readout.
            if app.frame.width < 1081 {
                XCTAssertFalse(battery.exists)
            } else {
                let english = language == "en"
                func check(_ label: String) {
                    XCTAssertTrue(battery.wait(for: \.label, toEqual: label, timeout: 4), label)
                }
                check(english ? "Battery about 9%, charging" : "电量约 9%，正在充电")
                XCTAssertGreaterThan(battery.frame.minX, button("tab.downloads").frame.maxX)
                XCTAssertLessThan(battery.frame.maxX, search.frame.minX)
                captureScreen("Battery charging \(language)")
                battery.tap()
                check(english ? "Battery about 9%" : "电量约 9%")
                battery.tap()
                check(english ? "Battery about 8%" : "电量约 8%")
                battery.tap()
                XCUIDevice.shared.press(.home)
                app.activate()
                check(english ? "Battery about 7%" : "电量约 7%")
            }
            app.terminate()
        }
    }

    func testCloudSavesOnGamePage() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for language in ["zh-Hans", "en"] {
            launch(language, game: true, cloud: "download")
            let saves = button("game.cloud")
            XCTAssertEqual(saves.label, language == "en" ? "Steam Cloud" : "Steam 云存档")
            XCTAssertEqual(saves.value as? String, language == "en"
                ? "Downloading · 7/12 · 58%" : "正在下载 · 7/12 · 58%")
            captureScreen("Cloud save progress \(language)")
            saves.tap()
            button("game.panel.close").tap()
            XCTAssertTrue(button("game.cloud").isHittable)
            button("game.main").tap()
            let note = app.descendants(matching: .any)["launch.cloud"].firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 15))
            captureScreen("Cloud save launch \(language)")
            launch(language, game: true, cloud: "off")
            XCTAssertTrue(button("game.main").isHittable)
            XCTAssertFalse(app.buttons["game.cloud"].firstMatch.exists)

            // If the game starts immediately, the result moves to the starting screen.
            app.terminate()
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "en" ? "en_US" : "zh_CN",
                                   "-BCDOrientation", "portrait", "-BCDTab", "starting", "-DeckFactSample", "cloud-synced"]
            app.launch()
            let ready = elements(language == "en" ? "Steam Cloud" : "Steam 云存档").firstMatch
            XCTAssertTrue(ready.waitForExistence(timeout: 15))
            XCTAssertEqual(ready.value as? String, language == "en" ? "Up to date" : "已同步")
            captureScreen("Cloud save starting \(language)")
        }
    }

    func testGameOptionsAndSearch() {
        continueAfterFailure = false
        // Use an actual turn from portrait even if a prior test ended in landscape.
        XCUIDevice.shared.orientation = .portrait
        for language in ["zh-Hans", "en"] {
            launch(language, game: true)
            button("detail.options").tap()
            let first = button("game.panel.tab.recommended")
            XCTAssertTrue(first.isSelected)
            XCTAssertEqual(first.label, language == "en" ? "Recommended" : "推荐")
            captureScreen("Quick picks \(language)")
            button("game.panel.row.quick.fps").tap()
            XCTAssertTrue(button("game.panel.choice.2").isSelected)
            button("game.panel.back").tap()
            button("game.panel.tab.settings").tap()
            XCTAssertTrue(button("game.panel.tab.settings").isSelected)
            captureScreen("Game settings \(language)")
            button("game.panel.tab.manage").tap()
            XCTAssertTrue(button("game.panel.tab.manage").isSelected)
            captureScreen("Management \(language)")
            button("game.panel.searchButton").tap()
            search("game.panel.lookup", "fps")
            captureScreen("Game search \(language)")
            rotateSearch(.landscapeLeft)
            captureScreen("Typing in landscape \(language)")
            rotateSearch(.portrait)
            app.textFields["game.panel.lookup"].firstMatch.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            rotateSearch(.landscapeLeft, editing: false)
            rotateSearch(.portrait, editing: false)
            button("game.panel.row.find.fps").tap()
            button("game.panel.choice.2").tap()
            XCTAssertTrue(button("game.panel.row.find.fps").exists)
            XCTAssertEqual(app.textFields["game.panel.lookup"].firstMatch.value as? String, "fps")
            button("game.panel.back").tap()
            XCTAssertTrue(button("game.panel.tab.manage").isSelected)
            button("game.panel.close").tap()
            app.terminate()
        }
    }

    func testSettingsTabsAndSearch() {
        continueAfterFailure = false
        for language in ["zh-Hans", "en"] {
            launch(language, settings: true, portrait: true)
            XCTAssertTrue(button("settings.directory.tab.recommended").isSelected)
            captureScreen("Settings directory \(language)")
            button("settings.directory.tab.more").tap()
            XCTAssertTrue(button("settings.list.recommended").exists)
            button("settings.directory.tab.support").tap()
            XCTAssertTrue(button("settings.list.logs").exists)
            search("settings.directory.search", "lut")
            button("settings.list.graphics").tap()
            let group = button("settings.graphics.expand.effects")
            XCTAssertEqual(group.value as? String, language == "en" ? "Expanded" : "已展开")
            captureScreen("Visual effects \(language)")
            group.tap()
            XCTAssertEqual(group.value as? String, language == "en" ? "Collapsed" : "已收起")
            app.terminate()
        }
    }

    private func launchNativeSettings(_ language: String) {
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "en" ? "en_US" : "zh_CN",
                               "-BCDOrientation", "device", "-BCDTab", "settings", "-BCDDuo", "1"]
        app.launch()
        button("settings.directory.tab.support").tap()
    }

    func testDirectoryFallbackIsForOneVisit() { checkFallback(native: false) }
    func testNativeDirectoryFallbackIsForOneVisit() { checkFallback(native: true) }

    private func checkFallback(native: Bool) {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for language in ["zh-Hans", "en"] {
            if native { launchNativeSettings(language) }
            else { launch(language, settings: true, portrait: true) }
            let split = app.frame.width >= 700
            let detail = app.buttons[native ? "settings.logs.expand.diagnostics" : "settings.graphics.expand.effects"].firstMatch
            if split { XCTAssertTrue(detail.waitForExistence(timeout: 10)) }
            search("settings.directory.search", "dxvk")
            if split {
                XCTAssertTrue(detail.exists, "No results should leave the open detail in place")
                app.textFields["settings.directory.search"].firstMatch.typeText("\n")
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
                XCTAssertTrue(detail.exists)
            }
            button("settings.directory.advanced").tap()
            let field = app.textFields["settings.all.search"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            XCTAssertEqual(field.value as? String, "dxvk")
            captureScreen((native ? "Native advanced search " : "Advanced search ") + language)
            if !split {
                let back = button("settings.back")
                if native {
                    XCTAssertEqual(back.label, language == "en" ? "Back to Settings" : "返回设置")
                    let title = language == "en" ? "Advanced Settings" : "高级设置"
                    XCTAssertTrue(app.navigationBars[title].exists)
                    let headings = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", title))
                    XCTAssertLessThanOrEqual(headings.count, 1)
                }
                back.tap()
            } else {
                button("settings.directory.tab.support").tap()
                button("settings.directory.tab.more").tap()
            }
            let advanced = app.buttons["settings.list.all"].firstMatch
            XCTAssertTrue(advanced.waitForExistence(timeout: 10))
            if !advanced.isHittable { app.buttons["settings.list.recommended"].firstMatch.swipeUp() }
            let row = button("settings.list.all")
            // On short phones the row can be hittable with its center over
            // the home indicator. Tap the title, clear of the system gesture.
            if !split && row.frame.maxY > app.frame.maxY - 44 {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.25)).tap()
            } else {
                row.tap()
            }
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            XCTAssertNotEqual(field.value as? String, "dxvk")
            app.terminate()
        }
    }

    func testNativeSettingsSearch() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for language in ["zh-Hans", "en"] {
            launchNativeSettings(language)
            let split = app.frame.width >= 700
            let previous = app.buttons["settings.logs.expand.diagnostics"].firstMatch
            if split { XCTAssertTrue(previous.waitForExistence(timeout: 10)) }
            search("settings.directory.search", "lut")
            if split {
                // Typing must not replace an open page such as an account sign-in.
                XCTAssertTrue(previous.exists)
                app.textFields["settings.directory.search"].firstMatch.typeText("\n")
            } else {
                button("settings.list.graphics").tap()
            }
            let effects = button("settings.graphics.expand.effects")
            XCTAssertEqual(effects.value as? String, language == "en" ? "Expanded" : "已展开")
            captureScreen("Native settings \(language)")
            app.terminate()
        }
    }

    func testTouchProfileSearch() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for (language, term) in [("zh-Hans", "格子解谜"), ("en", "survivors"),
                                 ("zh-Hans", "博德之门"), ("en", "BG3")] {
            launch(language, settings: true, portrait: true)
            search("settings.directory.search", term)
            button("settings.list.controls").tap()
            let group = button("settings.controls.expand.pointer")
            XCTAssertEqual(group.value as? String, language == "en" ? "Expanded" : "已展开")
            captureScreen("Touch profile search \(language) \(term)")
            app.terminate()
        }
    }

    func testLocalLayouts() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        for (language, term) in [("zh-Hans", "新建布局"), ("en", "new layout")] {
            launch(language, settings: true, portrait: true)
            search("settings.directory.search", term)
            button("settings.list.controls").tap()
            let group = button("settings.controls.expand.layouts")
            XCTAssertEqual(group.value as? String, language == "en" ? "Expanded" : "已展开")
            // The fixture has a custom layout selected so both old file
            // actions would be visible if restored by a future engine update.
            let labels = app.buttons.allElementsBoundByIndex.map(\.label)
            let english = language == "en"
            XCTAssertTrue(labels.contains { $0.hasPrefix(english ? "New layout" : "新建布局") })
            XCTAssertTrue(labels.contains(english ? "Delete “Custom Layout 1”" : "删除「自定义布局 1」"))
            for title in ["Share “", "共享「", "Add a layout from a file", "从文件添加布局"] {
                XCTAssertFalse(labels.contains { $0.hasPrefix(title) }, title)
            }
            captureScreen("Local layouts \(language)")
            app.terminate()
        }
    }

    func testFloatingBarMenuAfterResume() {
        continueAfterFailure = false
        for language in ["zh-Hans", "en"] {
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-BCDTab", "overlay-1",
                                   "-BCDOrientation", "portrait", "-DeckSessionTouch", "YES"]
            app.launch()
            let fold = button("session.bar.fold")
            let keyboard = app.buttons["session.bar.keyboard"]
            let expanded = keyboard.exists
            if !expanded { fold.tap() }
            XCTAssertTrue(keyboard.waitForExistence(timeout: 4))
            fold.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 4))
            // A visible icon can lose its accessibility hit target when the menu closes.
            for _ in 0..<2 {
                let menu = button("session.bar.menu")
                XCTAssertEqual(menu.label, language == "en" ? "Game Menu" : "游戏菜单")
                menu.tap()
                button("menu.row.resume").tap()
            }
            XCTAssertTrue(app.buttons["menu.row.resume"].waitForNonExistence(timeout: 4))
            // Waking the bar must not interfere with the existing drag or fire the fold button.
            let before = fold.frame
            let offset: CGFloat = before.midY < app.frame.midY ? 120 : -120
            func drag(_ delta: CGVector) {
                let start = fold.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                start.press(forDuration: 0.15, thenDragTo: start.withOffset(delta))
            }
            Thread.sleep(forTimeInterval: 4)
            drag(CGVector(dx: 0, dy: offset))
            let moved = fold.frame
            XCTAssertGreaterThan(abs(moved.midY - before.midY), 60)
            XCTAssertFalse(keyboard.exists)
            // Position and expansion persist across launches of the installed preview.
            drag(CGVector(dx: before.midX - moved.midX, dy: before.midY - moved.midY))
            if expanded { fold.tap() }
            app.terminate()
        }
    }

    func testRecommendedUpscaling() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let quick = "game.panel.row.quick.upscaling"
        let staged = "game.panel.row.bcd-fx-mode"
        let spatial = "game.panel.row.metalfx-upscale"
        for language in ["zh-Hans", "en"] {
            let english = language == "en"
            launch(language, game: true)
            button("detail.options").tap()
            XCTAssertTrue(button("game.panel.tab.recommended").isSelected)
            let link = button(quick)
            XCTAssertTrue(link.label.contains(english ? "Upscaling" : "超分"), link.label)
            XCTAssertGreaterThan(link.frame.midY, button("game.panel.row.quick.framegen").frame.midY)
            link.tap()
            let first = button(staged)
            let second = button(spatial)
            XCTAssertTrue(first.label.contains(english ? "Two-Stage MetalFX Upscaling" : "MetalFX 分级超分"), first.label)
            XCTAssertTrue(second.label.contains(english ? "Spatial Upscaling Only" : "纯空域超分"), second.label)
            XCTAssertLessThan(first.frame.midY, second.frame.midY)
            captureScreen("Upscaling \(language)")
            second.tap()
            let fit = button("game.panel.choice.1")
            XCTAssertTrue(fit.label.contains(english ? "Fit to Screen" : "适配屏幕"), fit.label)
            fit.tap()
            button(staged).tap()
            let balanced = button("game.panel.choice.3")
            XCTAssertTrue(balanced.label.contains(english ? "Balanced" : "均衡"), balanced.label)
            balanced.tap()
            XCTAssertTrue(button(staged).label.contains(english ? "Balanced" : "均衡"))
            XCTAssertFalse(app.buttons[spatial].exists)
            captureScreen("Saved spatial setting \(language)")
            button(staged).tap()
            button("game.panel.choice.0").tap()
            button(spatial).tap()
            XCTAssertTrue(button("game.panel.choice.1").isSelected)
            button("game.panel.back").tap()
            button("game.panel.back").tap()
            XCTAssertTrue(button("game.panel.tab.recommended").isSelected)
            XCTAssertTrue(button(quick).label.contains(english ? "Fit to Screen" : "适配屏幕"))
            app.terminate()
        }
    }

    func testWelcomeSettingsAndRelaunch() {
        continueAfterFailure = false
        launch("zh-Hans")
        expect("开始畅玩")
        select("English", from: "语言", capture: "Welcome zh-Hans")
        expect("Let's get you playing")
        launch("zh-Hans", settings: true)
        expect("Language")
        select("Follow System", from: "Language", capture: "Settings en")
        expect("语言")

        launch("en")
        expect("Let's get you playing")
        select("简体中文", from: "Language", capture: "Welcome en")
        expect("开始畅玩")
        launch("en", settings: true)
        expect("语言")
        select("跟随系统", from: "语言", capture: "Settings zh-Hans")
        expect("Language")
        app.terminate()
    }
}
