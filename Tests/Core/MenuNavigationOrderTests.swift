// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class MenuNavigationOrderTests: XCTestCase {
    private let here = CGRect(x: 0, y: 0, width: 44, height: 44)

    func testOnePointToleranceStaysAnchoredToNearestAdvance() {
        func check(_ direction: DeckMenuNavigation.Direction, _ near: CGRect, _ middle: CGRect, _ far: CGRect) {
            // Keep the keys in place and permute the geometry so every traversal
            // order is exercised regardless of the dictionary's hash seed.
            var frames: [String: CGRect] = ["here": here, "a": .zero, "b": .zero, "c": .zero]
            for (a, b, c) in [("a", "b", "c"), ("a", "c", "b"), ("b", "a", "c"),
                              ("b", "c", "a"), ("c", "a", "b"), ("c", "b", "a")] {
                frames[a] = near
                frames[b] = middle
                frames[c] = far
                XCTAssertEqual(DeckMenuNavigation.next("here", direction, frames: frames), b,
                               "\(direction) \(a) \(b) \(c)")
            }
        }

        func offset(_ x: CGFloat, _ y: CGFloat) -> CGRect { here.offsetBy(dx: x, dy: y) }
        check(.down, offset(150, 60), offset(90, 61), offset(30, 62))
        check(.up, offset(150, -60), offset(90, -61), offset(30, -62))
        check(.right, offset(60, 16), offset(61, 8), offset(62, 0))
        check(.left, offset(-60, 16), offset(-61, 8), offset(-62, 0))
    }

    func testEqualCrossDistanceUsesStableKeyInsideTolerance() {
        let frames = [
            "here": here,
            "z": here.offsetBy(dx: -40, dy: 60),
            "a": here.offsetBy(dx: 40, dy: 61),
            "outside": here.offsetBy(dx: 0, dy: 61.25)
        ]
        XCTAssertEqual(DeckMenuNavigation.next("here", .down, frames: frames), "a")
    }

    func testIneligibleFramesDoNotSetNearestAdvance() {
        let frames = [
            "here": here,
            "tooClose": here.offsetBy(dx: 1, dy: 0),
            "otherRow": here.offsetBy(dx: 12, dy: 22),
            "right": here.offsetBy(dx: 60, dy: 4)
        ]
        XCTAssertEqual(DeckMenuNavigation.next("here", .right, frames: frames), "right")
        XCTAssertEqual(DeckMenuNavigation.next("here", .down, frames: frames), "otherRow")
        XCTAssertNil(DeckMenuNavigation.next("here", .left, frames: frames))
        XCTAssertNil(DeckMenuNavigation.next("here", .up, frames: frames))
    }
}
