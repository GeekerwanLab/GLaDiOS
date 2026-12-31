// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MacPadTests: XCTestCase {
    func testNativeAndPerGameOptIn() throws {
        let suite = "org.gladios.macpad." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for game: UInt32 in [1086940, 1145350, 42] {
            XCTAssertFalse(DeckMacPad.mapsToKeys(game, defaults: defaults))
        }
        DeckMacPad.setMapping(true, for: 42, defaults: defaults)
        XCTAssertTrue(DeckMacPad.mapsToKeys(42, defaults: defaults))
        XCTAssertFalse(DeckMacPad.mapsToKeys(1086940, defaults: defaults))
        DeckMacPad.setMapping(false, for: 42, defaults: defaults)
        XCTAssertFalse(DeckMacPad.mapsToKeys(42, defaults: defaults))

        XCTAssertEqual(DeckMacPad.route(1091500, defaults: defaults), .xbox)
        XCTAssertFalse(DeckMacPad.mapsToKeys(1091500, defaults: defaults))
        DeckMacPad.setMapping(true, for: 1091500, defaults: defaults)
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(DeckMacPad.route(1091500, defaults: restored), .keyboard)
        XCTAssertEqual(DeckMacPad.route(1086940, defaults: restored), .native)
        DeckMacPad.setMapping(false, for: 1091500, defaults: defaults)
        XCTAssertEqual(DeckMacPad.route(1091500, defaults: restored), .xbox)
    }
}
