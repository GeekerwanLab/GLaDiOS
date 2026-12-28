// SPDX-License-Identifier: GPL-3.0-only
import XCTest

/// Only the offline app installed by language.py on the selected simulator.
@MainActor final class LanguageMenu: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "local.ideck.preview")

    private func launch(_ system: String, settings: Bool = false) {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(\(system))", "-AppleLocale", system == "en" ? "en_US" : "zh_CN",
                               "-BCDOrientation", settings ? "landscape" : "portrait",
                               "-BCDTab", settings ? "home" : "setup"]
        if settings { app.launchArguments += ["-DeckSettings", "YES"] }
        app.launch()
    }

    private func elements(_ title: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title))
    }

    private func expect(_ title: String) {
        XCTAssertTrue(elements(title).firstMatch.waitForExistence(timeout: 25), title)
    }

    private func select(_ language: String, from label: String, capture: String) {
        let button = app.buttons["settings.directory.language"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 25))
        XCTAssertEqual(button.label, label)
        XCTAssertTrue(button.isHittable)
        button.tap()
        expect(language)
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = capture
        image.lifetime = .keepAlways
        add(image)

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
