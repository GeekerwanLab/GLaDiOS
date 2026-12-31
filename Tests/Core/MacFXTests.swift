// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MacFXTests: XCTestCase {
    func testPanelLimitAndAspectRatio() {
        let mini = CGSize(width: 2316, height: 1512)
        let render = CGSize(width: 1158, height: 756)
        let matched = DeckMacFX(input: render, viewport: mini)
        XCTAssertEqual(matched?.input, render)
        XCTAssertEqual(matched?.output, mini)
        XCTAssertEqual(DeckMacFX(input: CGSize(width: 1600, height: 900), viewport: mini)?.output,
                       CGSize(width: 2316, height: 1303))
        XCTAssertEqual(DeckMacFX(input: CGSize(width: 640, height: 360), viewport: mini)?.output,
                       CGSize(width: 1280, height: 720))
        XCTAssertEqual(DeckMacFX(input: render, viewport: CGSize(width: 1800, height: 945))?.output,
                       CGSize(width: 1448, height: 945))
    }

    func testOriginalWhenAlreadyLargeOrUnusable() {
        let panel = CGSize(width: 1920, height: 1080)
        for size in [panel, .zero, CGSize(width: 2560, height: 1080),
                     CGSize(width: 480, height: 1440), CGSize(width: 1600.2, height: 900),
                     CGSize(width: CGFloat.nan, height: 480), CGSize(width: 640, height: CGFloat.infinity)] {
            XCTAssertNil(DeckMacFX(input: size, viewport: panel))
        }
        for axis in [CGFloat.nan, .infinity, 0, -1, 16385] {
            XCTAssertNil(DeckMacFX(input: CGSize(width: 640, height: 480), viewport: CGSize(width: axis, height: 1440)))
        }
    }

    func testOptInPerGameAcrossRelaunchAndControllerRoutes() throws {
        let name = "test.mac.fx." + UUID().uuidString
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        for game: UInt32 in [1086940, 870780, 1091500, 1145350, 1868140, 3117820, 424242] {
            XCTAssertFalse(DeckMacFX.enabled(for: game, defaults: settings))
            DeckMacFX.setEnabled(true, for: game, defaults: settings)
            XCTAssertTrue(DeckMacFX.enabled(for: game, defaults: try XCTUnwrap(UserDefaults(suiteName: name))))
            XCTAssertFalse(DeckMacFX.enabled(for: game + 1, defaults: settings))
            DeckMacFX.setEnabled(false, for: game, defaults: settings)
        }
        DeckMacFX.setEnabled(true, for: 0, defaults: settings)
        XCTAssertFalse(DeckMacFX.enabled(for: 0, defaults: settings))
        XCTAssertTrue(settings.persistentDomain(forName: name)?.isEmpty ?? true)
    }
}
