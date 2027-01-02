import Foundation
import XCTest
@testable import DeckCore

final class MacInputTests: XCTestCase {
    func testSmallBudgetDoesNotSwitchToAnUnrelatedAspect() {
        let square = CGSize(width: 2048, height: 2048)
        let wide = CGSize(width: 3000, height: 1000)
        XCTAssertEqual(DeckDisplayPolicy.recommended(square, pixelLimit: 1).value, "640x640")
        XCTAssertEqual(DeckDisplayPolicy.recommended(wide, pixelLimit: 1).value, "1080x360")
    }

    func testBudgetedMinimumRespectsPanelAndExistingModes() {
        let cases = [
            (2622, 1206, 1, "782x360"),
            (2732, 2048, 1, "640x480"),
            (2200, 2000, 368_640, "640x582"),
            (640, 481, 1, "640x480"),          // Clip to the panel's even dimensions.
            (1240, 1120, 368_640, "640x578"),  // Keep the existing valid candidate.
            (2316, 1512, Int.max, "1158x756")  // Preserve the 2x2 shortcut.
        ]
        for (w, h, limit, expected) in cases {
            for panel in [CGSize(width: w, height: h), CGSize(width: h, height: w)] {
                let mode = DeckDisplayPolicy.recommended(panel, memory: 8 << 30, pixelLimit: limit)
                XCTAssertEqual(mode.value, expected, "\(panel) limit=\(limit)")
            }
        }
    }

    func testMacUsesFullPanelAndSharedKeyboardCodes() throws {
        for (w, h) in [(2622, 1206), (2868, 1320), (2266, 1488), (2752, 2064)] {
            let panel = CGSize(width: w, height: h)
            let mode = DeckDisplayPolicy.recommended(panel, memory: 8 << 30)
            let reduced = DeckDisplayPolicy.recommended(panel, memory: 8 << 30, pixelLimit: 368_640)
            XCTAssertLessThanOrEqual(reduced.w * reduced.h, 368_640)
            XCTAssertEqual(Double(reduced.w) / Double(reduced.h), Double(w) / Double(h), accuracy: 0.003)
            let surface = CGRect(origin: .zero, size: panel)
            let viewport = try XCTUnwrap(DeckMacViewport(size: CGSize(width: mode.w, height: mode.h), in: surface))
            XCTAssertLessThan(surface.width - viewport.rect.width, 2.1)
            XCTAssertLessThan(surface.height - viewport.rect.height, 2.1)
            let bottomRight = try XCTUnwrap(viewport.windowPoint(
                CGPoint(x: viewport.rect.maxX - viewport.scale, y: viewport.rect.maxY - viewport.scale), captured: false))
            XCTAssertEqual(bottomRight.x, CGFloat(mode.w - 1), accuracy: 0.001)
            XCTAssertEqual(bottomRight.y, 1, accuracy: 0.001)
        }
        XCTAssertEqual(DeckMacButton.pad("Menu"), .key(53, "\u{1b}"))
        XCTAssertEqual(DeckMacButton.pad("B"), DeckMacButton.layout(0x1B))
        XCTAssertEqual(DeckMacButton.pad("A"), .key(36, "\r"))
        XCTAssertEqual(DeckMacButton.pad("LT"), .mouse(1))
        XCTAssertEqual(DeckMacButton.pad("RT"), .mouse(0))
        XCTAssertEqual(DeckMacButton.layout(0x57), .key(13, "w"))
        XCTAssertEqual(DeckMacButton.layout(0x30), .key(29, "0"))
        XCTAssertEqual(DeckMacButton.layout(0x10), .modifier(0xe1))
        XCTAssertNil(DeckMacButton.layout(-1))
        XCTAssertNil(DeckMacButton.layout(.max))
        for name in ["D↑", "D↓", "D←", "D→", "X", "Y", "LB", "RB", "View", "L3", "R3"] {
            XCTAssertNotNil(DeckMacButton.pad(name))
        }
    }

    func testLetterboxAndWindowCoordinates() throws {
        let size = CGSize(width: 320, height: 200)
        let portrait = try XCTUnwrap(DeckMacViewport(size: size, in: CGRect(x: 10, y: 50, width: 640, height: 800)))
        XCTAssertEqual(portrait.rect, CGRect(x: 10, y: 250, width: 640, height: 400))
        XCTAssertNil(portrait.windowPoint(CGPoint(x: 40, y: 180), captured: false))
        XCTAssertEqual(portrait.windowPoint(CGPoint(x: 40, y: 180), captured: true), CGPoint(x: 15, y: 200))
        let p = try XCTUnwrap(portrait.windowPoint(CGPoint(x: 170, y: 350), captured: false))
        XCTAssertEqual(p, CGPoint(x: 80, y: 150))
        XCTAssertEqual(DeckMacViewport.convert(p, height: 200, flipped: false), p)
        XCTAssertEqual(DeckMacViewport.convert(p, height: 200, flipped: true), CGPoint(x: 80, y: 50))
        let landscape = try XCTUnwrap(DeckMacViewport(size: size, in: CGRect(x: 0, y: 0, width: 960, height: 400)))
        XCTAssertEqual(landscape.rect, CGRect(x: 160, y: 0, width: 640, height: 400))
        XCTAssertEqual(landscape.windowPoint(CGPoint(x: 320, y: 100), captured: false), p)
        XCTAssertNil(landscape.windowPoint(.zero, captured: false))
        XCTAssertEqual(landscape.windowPoint(CGPoint(x: 960, y: 440), captured: true), CGPoint(x: 320, y: 0))
        XCTAssertNil(landscape.windowPoint(CGPoint(x: CGFloat.nan, y: 0), captured: true))
        XCTAssertNil(DeckMacViewport(size: .zero, in: portrait.rect))
        XCTAssertNil(DeckMacViewport(size: size, in: .zero))
        XCTAssertNil(DeckMacViewport(size: size, in: .null))
    }

    func testFocusLossReleasesOnce() {
        var input = DeckMacInput()
        let target = CGPoint(x: 8, y: 67)
        XCTAssertNil(input.pointer(.leftMouseDragged, point: target))
        XCTAssertEqual(input.pointer(.leftMouseDown, point: .zero, clicks: 2)?.clickCount, 2)
        XCTAssertNil(input.pointer(.leftMouseDown, point: target))
        XCTAssertNil(input.pointer(.mouseMoved, point: target))
        XCTAssertEqual(input.pointer(.leftMouseDragged, point: target)?.locationInWindow, target)
        func press(_ code: Int, down: Bool = true) -> DeckMacEvent? {
            input.key(code, down: down, characters: "W", unmodified: "w", flags: .shift)
        }
        let w = press(26)
        XCTAssertEqual(w?.keyCode, 13)
        XCTAssertEqual(w?.characters, "W")
        XCTAssertEqual(w?.charactersIgnoringModifiers, "w")
        XCTAssertEqual(w?.modifierFlags, .shift)
        XCTAssertEqual(w?.isARepeat, false)
        XCTAssertEqual(press(26)?.isARepeat, true)
        XCTAssertEqual(press(79)?.keyCode, 124)
        let release = input.releaseAll()
        XCTAssertEqual(release.map(\.type), [.leftMouseUp, .keyUp, .keyUp])
        XCTAssertEqual(release[0].locationInWindow, target)
        XCTAssertEqual(release[0].clickCount, 2)
        XCTAssertEqual(release.dropFirst().map(\.keyCode), [13, 124])
        XCTAssertTrue(input.releaseAll().isEmpty)
        XCTAssertNil(press(26, down: false))
        XCTAssertNil(input.pointer(.leftMouseUp, point: target))
        XCTAssertEqual(input.pointer(.mouseMoved, point: target)?.type, .mouseMoved)
        XCTAssertEqual(press(26)?.isARepeat, false)
        XCTAssertEqual(press(26, down: false)?.type, .keyUp)
        XCTAssertTrue(input.releaseAll().isEmpty)
    }

    func testCancelledDragReleasesOnlyMouseAndPreservesClickCount() {
        var input = DeckMacInput()
        let edge = CGPoint(x: 320, y: 0)
        _ = input.key(26, down: true, characters: "w", unmodified: "w", flags: [])
        _ = input.pointer(.leftMouseDown, point: .zero, clicks: 2)
        _ = input.pointer(.leftMouseDragged, point: edge, clicks: 2)
        XCTAssertEqual(input.endDrag(), DeckMacEvent(type: .leftMouseUp, locationInWindow: edge, clickCount: 2))
        XCTAssertNil(input.endDrag())
        XCTAssertNil(input.pointer(.leftMouseUp, point: .zero))
        XCTAssertEqual(input.pointer(.leftMouseDown, point: .zero)?.clickCount, 1)
        let release = input.releaseAll()
        XCTAssertEqual(release.map(\.type), [.leftMouseUp, .keyUp])
        XCTAssertEqual(release.first?.clickCount, 1)
    }

    func testVirtualKeysHaveNoCollisions() {
        let codes = (0...255).compactMap(DeckMacInput.virtualKey)
        XCTAssertEqual(codes.count, 60)
        XCTAssertEqual(DeckMacInput.virtualKey(74), 115)
        XCTAssertEqual(DeckMacButton.layout(0x24), .key(115, "\u{f729}"))
        XCTAssertEqual(DeckMacButton.layout(0x70), .key(122, "\u{f704}"))
        XCTAssertEqual(DeckMacButton.layout(0x7B), .key(111, "\u{f70f}"))
        XCTAssertTrue(DeckPointerShortcut.supported.allSatisfy { DeckMacButton.layout($0) != nil })
        XCTAssertEqual(Set(codes).count, codes.count)
        XCTAssertEqual([4, 22, 7, 26].compactMap(DeckMacInput.virtualKey), [0, 1, 2, 13])
        XCTAssertEqual([80, 79, 81, 82].compactMap(DeckMacInput.virtualKey), [123, 124, 125, 126])
        XCTAssertNil(DeckMacInput.virtualKey(-1))
        XCTAssertNil(DeckMacInput.virtualKey(.max))
    }
}
