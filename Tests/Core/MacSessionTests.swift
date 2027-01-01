// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MacSessionTests: XCTestCase {
    func testMenuAndEscapeDoNotCompete() {
        for width: CGFloat in [280, 320, 375, 667, 1133] {
            let size = CGSize(width: width, height: 375)
            let safe = CGRect(origin: .zero, size: size)
            func tools(_ collapsed: Bool, _ note: Bool) -> [DeckPlayLayout.Tool] {
                let layout = DeckPlayLayout(viewport: size, safe: safe, anchor: .zero, collapsed: collapsed,
                                            layouts: true, help: true, highlightHelp: note, escape: true)
                XCTAssertTrue(safe.contains(layout.frame))
                XCTAssertEqual(layout.frame.width, CGFloat(layout.tools.count) * DeckPlayLayout.button)
                return layout.tools
            }
            XCTAssertEqual(tools(true, false), [.fold, .menu])
            XCTAssertEqual(tools(true, true), [.fold, .help, .menu])
            let expanded = tools(false, true)
            XCTAssertEqual(expanded.last, .menu)
            XCTAssertTrue(expanded.contains(.help))
            XCTAssertEqual(expanded.contains(.escape), width >= 356)
            let notice = DeckPlayLayout(viewport: size, safe: safe, anchor: .zero, collapsed: false,
                                        layouts: true, help: true, highlightHelp: true, escape: true, noticeOnly: true)
            XCTAssertEqual(notice.tools, [.help])
            XCTAssertEqual(notice.frame.width, 44)
            let windows = DeckPlayLayout(viewport: size, safe: safe, anchor: .zero, collapsed: false, layouts: true)
            XCTAssertEqual(windows.tools, [.fold, .keyboard, .pad, .layouts, .edit, .menu])
        }
    }

    func testDetailedHUDUsesLetterboxWhenAllSlotsAreOccupied() {
        let safe = CGRect(x: 2, y: 2, width: 830, height: 1206)
        let top = CGRect(x: 0, y: 0, width: 834, height: 318)
        let bottom = CGRect(x: 0, y: 892, width: 834, height: 318)
        let controls = [
            CGRect(x: 20, y: 30, width: 120, height: 180), CGRect(x: 694, y: 30, width: 120, height: 180),
            CGRect(x: 20, y: 990, width: 148, height: 186), CGRect(x: 666, y: 990, width: 148, height: 186),
            CGRect(x: 330, y: 1060, width: 160, height: 50), CGRect(x: 351, y: 2, width: 132, height: 44)
        ]
        let preferred = CGRect(x: 309, y: 20, width: 216, height: 142)
        let origin = DeckPlayLayout.freeHUDOrigin(preferred, in: safe, bars: [top, bottom], avoiding: controls)
        let result = CGRect(origin: origin, size: preferred.size)
        XCTAssertTrue(top.contains(result))
        XCTAssertTrue(controls.allSatisfy { !$0.intersects(result) })
        XCTAssertEqual(preferred.midX, result.midX)
        XCTAssertEqual(result.minY, 50)
        XCTAssertEqual(DeckPlayLayout.freeHUDOrigin(result, in: safe, bars: [top], avoiding: controls), origin)
        XCTAssertEqual(DeckPlayLayout.freeHUDOrigin(preferred, in: safe, bars: [], avoiding: [safe]), preferred.origin)
        XCTAssertEqual(DeckPlayLayout.freeHUDOrigin(preferred, in: .zero, bars: [], avoiding: controls), preferred.origin)
    }

    func testPerGameBarDoesNotChangeAnotherGameOrControllerRouting() {
        let name = "DeckMacSessionTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: DeckPlayVisibility.key)
        DeckMacPad.setRoute(.keyboard, for: 7, defaults: defaults)
        XCTAssertNil(DeckMacPad.barOverride(7, defaults: defaults))
        DeckMacPad.setBar(false, for: 7, defaults: defaults)
        XCTAssertEqual(DeckMacPad.barOverride(7, defaults: defaults), false)
        XCTAssertNil(DeckMacPad.barOverride(8, defaults: defaults))
        XCTAssertTrue(defaults.bool(forKey: DeckPlayVisibility.key))
        XCTAssertTrue(DeckMacPad.mapsToKeys(7, defaults: defaults))
        DeckMacPad.setBar(nil, for: 7, defaults: defaults)
        XCTAssertNil(DeckMacPad.barOverride(7, defaults: defaults))
    }

    func testMenuControllerFocusSwitchAndRepeats() {
        var keys = DeckMacMenuKeys()
        func press(_ bits: UInt16, _ t: Double, _ open: Bool = true) -> DeckMacMenuKeys.Command? {
            keys.sample(bits, time: t, inMenu: open, shortcut: "")
        }
        XCTAssertNil(press(0x30, 0, false))
        XCTAssertNil(press(0x30, 1, false))
        XCTAssertNil(press(0, 2, false))
        XCTAssertNil(press(0x20, 2.1, false))
        XCTAssertEqual(press(0x30, 2.2, false), .menu)
        XCTAssertNil(press(0x30, 2.3))
        XCTAssertNil(press(0, 2.4))
        XCTAssertEqual(press(2, 3), .down)
        XCTAssertNil(press(2, 3.1))
        XCTAssertEqual(press(2, 3.4), .down)
        XCTAssertNil(press(2, 3.41))
        XCTAssertEqual(press(0x200, 4), .next)
        XCTAssertEqual(press(0x100, 4.1), .previous)
        XCTAssertEqual(press(0x1000, 5), .accept)
        XCTAssertNil(press(0x1000, 7))
        XCTAssertEqual(press(0x2000, 8), .back)
        XCTAssertNil(press(0x2000, 10))
        XCTAssertNil(press(0x1000, 11, false))
        XCTAssertNil(press(4, 11.2, false))
        keys = DeckMacMenuKeys()
        XCTAssertNil(press(0x1000, 12))
    }

    func testHoldChoiceFiresOnceAndAlwaysAllowsChord() {
        for (mode, key, delay) in [("start", UInt16(0x10), 0.8), ("guide", UInt16(0x400), 0.5)] {
            var keys = DeckMacMenuKeys()
            func press(_ bits: UInt16, _ t: Double) -> DeckMacMenuKeys.Command? {
                keys.sample(bits, time: t, inMenu: false, shortcut: mode)
            }
            XCTAssertNil(press(0, 0))
            XCTAssertNil(press(key, 1))
            XCTAssertNil(press(key, 1 + delay - 0.01))
            XCTAssertEqual(press(key, 1 + delay + 0.01), .menu)
            XCTAssertNil(press(key, 4))
            XCTAssertNil(press(0, 5))
            XCTAssertNil(press(key, 6))
            XCTAssertNil(press(0, 6.1))
            XCTAssertNil(press(0, 7))
            XCTAssertEqual(press(0x30, 8), .menu)
        }
    }
}
