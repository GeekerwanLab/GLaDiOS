// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MacPadTests: XCTestCase {
    func testSharedXboxAndPerGameAlternatives() throws {
        let suite = "org.gladios.macpad." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        for game: UInt32 in [870780, 1091500, 1086940, 1145350, 42] {
            XCTAssertFalse(DeckMacPad.mapsToKeys(game, defaults: defaults))
            XCTAssertEqual(DeckMacPad.route(game, defaults: defaults), .xbox)
        }
        // A saved keyboard preference predating the route picker still wins.
        defaults.set(true, forKey: "GLaDiOS.mac.pad.v1.870780.keys")
        DeckMacPad.setRoute(.native, for: 42, defaults: defaults)
        DeckMacPad.setRoute(.native, for: 1091500, defaults: defaults)
        let restored = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(DeckMacPad.route(870780, defaults: restored), .keyboard)
        XCTAssertEqual(DeckMacPad.route(42, defaults: restored), .native)
        XCTAssertEqual(DeckMacPad.route(1091500, defaults: restored), .xbox)
        XCTAssertEqual(DeckMacPad.route(1086940, defaults: restored), .xbox)
        DeckMacPad.setRoute(.native, for: 870780, defaults: restored)
        XCTAssertFalse(DeckMacPad.mapsToKeys(870780, defaults: defaults))
        XCTAssertEqual(DeckMacPad.route(870780, defaults: defaults), .native)
        DeckMacPad.setRoute(.keyboard, for: 42, defaults: restored)
        XCTAssertTrue(DeckMacPad.mapsToKeys(42, defaults: defaults))
        DeckMacPad.setRoute(.xbox, for: 42, defaults: defaults)
        XCTAssertEqual(DeckMacPad.route(42, defaults: restored), .xbox)
        XCTAssertNil(DeckMacPad.Route(rawValue: "外接手柄直连"))
        XCTAssertNil(DeckMacPad.Route(rawValue: "Xbox Controller"))
    }
}
