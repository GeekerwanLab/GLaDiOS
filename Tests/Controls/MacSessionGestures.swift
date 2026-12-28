// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest

@MainActor final class MacSessionGestures: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "local.ideck.preview")

    private func start(_ scenario: String, portrait: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-BCDOrientation", portrait ? "portrait" : "landscape",
                               "-DeckMacSample", scenario, "-DeckNoPad", scenario == "hud" ? "NO" : "YES"]
        app.launch()
        XCUIDevice.shared.orientation = portrait ? .portrait : .landscapeLeft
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

    func testCancelBeforeJIT() {
        start("cancel")
        tap("start.cancel")
        XCTAssertTrue(app.buttons["start.cancel"].waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
        XCTAssertFalse(app.staticTexts["mac.trace"].exists)
    }

    func testFailureStaysVisibleUntilDismissed() {
        start("failure")
        let back = app.buttons["start.library"]
        XCTAssertTrue(back.waitForExistence(timeout: 7))
        snapshot("failure")
        XCTAssertFalse(app.buttons["start.cancel"].exists)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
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
        tap("session.bar.escape")
        guest("Esc 2 · Tap 0 · Quit 0")
    }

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
    }

    func testControllerCanRestoreHiddenBar() {
        start("controller", portrait: true)
        guest()
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        tap("menu.tab.controls")
        tap("menu.row.deckBar")
        tap("menu.close")
        XCTAssertTrue(app.buttons["session.bar.menu"].waitForExistence(timeout: 3))
        guest()
    }

    func testHiddenBarKeepsClientNoticeWithoutBlockingTheGame() {
        start("notice")
        guest()
        XCTAssertFalse(app.buttons["session.bar.menu"].exists)
        tap("session.bar.help")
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
