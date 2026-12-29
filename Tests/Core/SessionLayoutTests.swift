import XCTest
@testable import DeckCore

final class SessionLayoutTests: XCTestCase {
    func testVisibilityInheritsOrOverridesOnlyTheCurrentGame() {
        for fallback in [false, true] {
            let legacy = DeckPlayVisibility(fallback: fallback)
            XCTAssertEqual(legacy.visible, fallback)
            var game = legacy
            game.setVisible(!fallback)
            XCTAssertEqual(game.override, !fallback)
            XCTAssertEqual(legacy.visible, fallback)
            XCTAssertEqual(DeckPlayVisibility(fallback: !fallback, override: fallback).visible, fallback)
            game.setVisible(fallback)
            XCTAssertNil(game.override)
        }
        XCTAssertTrue(DeckPlayVisibility.acceptsTouch(y: 66, safeTop: 0))
        XCTAssertTrue(DeckPlayVisibility.acceptsTouch(y: 86, safeTop: 24))
        XCTAssertFalse(DeckPlayVisibility.acceptsTouch(y: 110, safeTop: 24))
        XCTAssertFalse(DeckPlayVisibility.acceptsTouch(y: -1, safeTop: 0))
    }

    func testOnlyTheVisibleToolbarInterceptsTouches() {
        let windows: [(CGSize, CGRect)] = [
            (.init(width: 1210, height: 834), .init(x: 0, y: 24, width: 1210, height: 790)),
            (.init(width: 834, height: 1210), .init(x: 0, y: 24, width: 834, height: 1166)),
            (.init(width: 320, height: 568), .init(x: 0, y: 20, width: 320, height: 548)),
            (.init(width: 852, height: 393), .init(x: 59, y: 0, width: 734, height: 372))
        ]
        for (screen, safe) in windows {
            for x: CGFloat in [0, 0.5, 1, -.infinity, .nan] {
                for layouts in [true, false] {
                    let anchor = CGPoint(x: x, y: x)
                    let open = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                              collapsed: false, layouts: layouts)
                    let folded = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                                collapsed: true, layouts: layouts)
                    XCTAssertEqual(folded.tools, [.fold, .menu])
                    let quick = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                               collapsed: true, layouts: layouts, quickSwitch: true)
                    XCTAssertEqual(quick.tools, [.fold, .pad, .menu])
                    XCTAssertEqual(quick.frame.size, CGSize(width: 132, height: 44))
                    XCTAssertTrue(safe.contains(quick.frame))
                    let mac = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor, collapsed: true,
                                             layouts: true, help: true, highlightHelp: true, quickSwitch: true, escape: true)
                    XCTAssertEqual(mac.tools, [.fold, .pad, .help, .menu])
                    XCTAssertTrue(safe.contains(mac.frame))
                    let hidden = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor, collapsed: true,
                                                layouts: true, help: true, quickSwitch: true, escape: true, noticeOnly: true)
                    XCTAssertEqual(hidden.tools, [.help])
                    let full = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                              collapsed: false, layouts: layouts, quickSwitch: true)
                    XCTAssertEqual(full.tools, open.tools)
                    let expandedMac = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                                     collapsed: false, layouts: true, help: true)
                    let closedMac = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                                   collapsed: true, layouts: true, help: true)
                    XCTAssertEqual(expandedMac.tools, [.fold, .keyboard, .pad, .layouts, .edit, .help, .menu])
                    XCTAssertEqual(closedMac.tools, [.fold, .menu])
                    let notice = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                                collapsed: true, layouts: true, help: true, highlightHelp: true)
                    XCTAssertEqual(notice.tools, [.fold, .help, .menu])
                    XCTAssertEqual(notice.frame.width, 132)
                    XCTAssertTrue(safe.contains(notice.frame))
                    let noHelp = DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor,
                                                collapsed: true, layouts: false, highlightHelp: true)
                    XCTAssertEqual(noHelp.tools, [.fold, .menu])
                    XCTAssertTrue(safe.contains(expandedMac.frame))
                    XCTAssertEqual(expandedMac.frame.width, 308)
                    XCTAssertEqual(open.tools, layouts ? [.fold, .keyboard, .pad, .layouts, .edit, .menu]
                                                       : [.fold, .keyboard, .pad, .edit, .menu])
                    XCTAssertEqual(folded.frame.size, CGSize(width: 88, height: 44))
                    XCTAssertEqual(open.frame.size, CGSize(width: layouts ? 264 : 220, height: 44))
                    XCTAssertTrue(safe.contains(open.frame))
                    XCTAssertTrue(safe.contains(folded.frame))
                    XCTAssertLessThan(folded.frame.width, open.frame.width / 2)
                    XCTAssertFalse(open.frame.contains(CGPoint(x: open.frame.maxX + 1, y: open.frame.midY)))
                    XCTAssertEqual(open.frame.width, CGFloat(open.tools.count) * DeckPlayLayout.button)
                }
            }
        }
    }

    func testAvoidsTouchControlsWithoutOverwritingSavedPosition() {
        let screen = CGSize(width: 1158, height: 756)
        let safe = CGRect(origin: .zero, size: screen)
        let rt = CGRect(x: 1006, y: 0, width: 122, height: 75)
        let rb = rt.offsetBy(dx: 0, dy: 80)
        let anchor = CGPoint(x: 0.916, y: 0)
        for folded in [false, true] {
            func layout(_ obstacles: [CGRect], shift: CGSize = .zero) -> DeckPlayLayout {
                DeckPlayLayout(viewport: screen, safe: safe, anchor: anchor, shift: shift,
                               collapsed: folded, layouts: true, avoiding: obstacles)
            }
            let original = layout([]).frame
            XCTAssertTrue(rt.intersects(original))
            let free = layout([rb, rt]).frame
            XCTAssertTrue(safe.contains(free))
            XCTAssertLessThanOrEqual(free.maxX, rt.minX - 4)
            XCTAssertEqual(free.minY, original.minY)
            // An entire row of custom keys can require a vertical move.
            let row = CGRect(x: 0, y: 0, width: safe.width, height: 50)
            XCTAssertEqual(layout([row]).frame.minY, 54)
            XCTAssertEqual(layout([row]).frame.minX, original.minX)
            XCTAssertEqual(layout([safe]).frame, original)
            XCTAssertEqual(layout([rt], shift: CGSize(width: -10, height: 1)).frame,
                           layout([], shift: CGSize(width: -10, height: 1)).frame)
            XCTAssertEqual(layout([]).frame, original)
        }
    }

    func testDragStartsFromClampedCenterAndSurvivesRotation() {
        let screen = CGSize(width: 1210, height: 834)
        let safe = CGRect(origin: .zero, size: screen)
        let bar = DeckPlayLayout(viewport: screen, safe: safe, anchor: .init(x: 1, y: 0),
                                 collapsed: false, layouts: false)
        let end = bar.moved(by: CGSize(width: -27, height: 33), in: screen)
        let moved = DeckPlayLayout(viewport: screen, safe: safe, anchor: end, collapsed: false, layouts: false)
        XCTAssertEqual(moved.frame.midX, bar.frame.midX - 27, accuracy: 0.01)
        XCTAssertEqual(moved.frame.midY, bar.frame.midY + 33, accuracy: 0.01)
        let phone = CGRect(x: 0, y: 58, width: 393, height: 760)
        let rotated = DeckPlayLayout(viewport: .init(width: 393, height: 852), safe: phone,
                                    anchor: end, collapsed: false, layouts: true)
        XCTAssertTrue(phone.contains(rotated.frame))
        XCTAssertEqual(rotated.frame.width, 264)
    }

    func testWrappedChoicesAndVerticalNavigation() {
        typealias N = DeckMenuNavigation
        let frames: [String: CGRect] = [
            "row": .init(x: 0, y: 0, width: 260, height: 83),
            "left": .init(x: 0, y: 90, width: 98, height: 44),
            "right": .init(x: 106, y: 90, width: 145, height: 44),
            "wrap": .init(x: 0, y: 140, width: 130, height: 44),
            "slider": .init(x: 0, y: 195, width: 260, height: 77),
            "hidden": .zero
        ]
        XCTAssertEqual(N.next("row", .down, frames: frames), "right")
        XCTAssertEqual(N.next("right", .left, frames: frames), "left")
        XCTAssertEqual(N.next("right", .down, frames: frames), "wrap")
        XCTAssertEqual(N.next("wrap", .down, frames: frames), "slider")
        XCTAssertEqual(N.next("slider", .up, frames: frames), "wrap")
        XCTAssertNil(N.next("slider", .left, frames: frames))
        XCTAssertNil(N.next("wrap", .right, frames: frames))
        XCTAssertNil(N.next("row", .up, frames: frames))
    }
}
