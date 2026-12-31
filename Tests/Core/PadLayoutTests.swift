// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class PadLayoutTests: XCTestCase {
    private let names = ["LS", "RS", "LT", "LB", "RB", "RT", "D↑", "D←", "D→", "D↓",
                         "Y", "X", "B", "A", "View", "Menu", "L3", "R3"]
    private let screens: [DeckPadLayout] = [
        .init(width: 667, height: 375),
        .init(width: 812, height: 375, left: 50, right: 50, bottom: 21),
        .init(width: 844, height: 390, left: 47, right: 47, bottom: 21),
        .init(width: 852, height: 393, left: 59, right: 59, bottom: 20),
        .init(width: 956, height: 440, left: 62, right: 62, bottom: 21),
        .init(width: 1133, height: 744, top: 24, bottom: 20),
        .init(width: 1210, height: 834, top: 24, bottom: 20),
        .init(width: 1376, height: 1032, top: 24, bottom: 20),
        .init(width: 320, height: 568, top: 20),
        .init(width: 375, height: 667),
        .init(width: 393, height: 852, top: 59, bottom: 34),
        .init(width: 440, height: 956, top: 62, bottom: 34),
        .init(width: 744, height: 1133, top: 24, bottom: 20),
        .init(width: 1032, height: 1376, top: 24, bottom: 20)
    ]

    // Match BCDTouchGeometry.inside. Round targets can have overlapping
    // bounding boxes in the diamond without sharing any touch points.
    private func frame(_ button: DeckPadLayout.Button, in s: DeckPadLayout) -> CGRect {
        let d = button.diameter
        let w, h: Double
        switch button.name {
        case "LT", "LB", "RT", "RB": (w, h) = (d * 1.6, d * 0.74)
        case "Menu", "View": (w, h) = (d * 1.2, d * 0.5)
        case "L3", "R3": (w, h) = (d * 0.8, d * 0.8)
        default: (w, h) = (d, d)
        }
        return CGRect(x: button.x * s.width - w / 2, y: button.y * s.height - h / 2, width: w, height: h)
    }

    private func gap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let r = (a.width == a.height ? a.width / 2 : 0) + (b.width == b.height ? b.width / 2 : 0)
        let x = abs(a.midX - b.midX) - (a.width + b.width) / 2 + r
        let y = abs(a.midY - b.midY) - (a.height + b.height) / 2 + r
        return hypot(max(0, x), max(0, y)) - r
    }

    func testTouchSizesAndClearanceInBothOrientations() {
        for s in screens {
            let buttons = s.buttons()
            XCTAssertEqual(buttons.map(\.name), names)
            let frames = buttons.map { frame($0, in: s) }
            for (i, box) in frames.enumerated() {
                let minimum = ["View", "Menu"].contains(buttons[i].name) ? 28.0 : 44.0
                XCTAssertGreaterThanOrEqual(min(box.width, box.height), minimum - 0.001, "\(buttons[i].name) \(s)")
                XCTAssertGreaterThanOrEqual(box.minX, max(16, s.left))
                XCTAssertLessThanOrEqual(box.maxX, s.width - max(16, s.right))
                XCTAssertGreaterThanOrEqual(box.minY, max(8, s.top))
                XCTAssertLessThanOrEqual(box.maxY, s.height - max(8, s.bottom))
                for j in 0..<i {
                    XCTAssertGreaterThanOrEqual(gap(box, frames[j]), 7.999, "\(names[i]) \(names[j]) \(s)")
                }
            }
            checkToolbar(s, buttons)
        }
    }

    private func checkToolbar(_ s: DeckPadLayout, _ buttons: [DeckPadLayout.Button]) {
        let size = CGSize(width: s.width, height: s.height)
        let safe = CGRect(x: s.left, y: s.top, width: s.width - s.left - s.right,
                          height: s.height - s.top - s.bottom)
        let obstacles = buttons.map { frame($0, in: s) }
        for folded in [false, true] {
            let bar = DeckPlayLayout(viewport: size, safe: safe, anchor: CGPoint(x: 0.5, y: 0),
                                     collapsed: folded, layouts: true, help: true, escape: true, avoiding: obstacles)
            XCTAssertFalse(obstacles.contains { $0.intersects(bar.frame) }, "\(s)")
        }
    }

    func testAutoHUDCanUseTheRowBelowTheToolbarOnPortraitPhones() {
        let s = DeckPadLayout(width: 393, height: 852, top: 59, bottom: 34)
        let safe = CGRect(x: 2, y: 61, width: 389, height: 755)
        let bar = CGRect(x: 152.5, y: 61, width: 88, height: 44)
        let controls = (s.buttons().map { frame($0, in: s) } + [bar]).map { $0.insetBy(dx: -4, dy: -4) }
        var hud = CGRect(x: 69, y: 784, width: 255, height: 26)
        XCTAssertTrue(controls.contains { $0.intersects(hud) })
        hud.origin = DeckPlayLayout.freeHUDOrigin(hud, in: safe, bars: [], avoiding: controls)
        XCTAssertFalse(controls.contains { $0.intersects(hud) })
        XCTAssertGreaterThan(hud.minY, bar.maxY)
        XCTAssertLessThan(hud.maxY, 150)
        XCTAssertEqual(DeckPlayLayout.freeHUDOrigin(hud, in: safe, bars: [], avoiding: controls), hud.origin)
    }

    func testReachStaysBoundedOnTabletsAndWidePhones() {
        for s in screens {
            let boxes = Dictionary(uniqueKeysWithValues: s.buttons().map { ($0.name, frame($0, in: s)) })
            let stick = boxes["RS"]!
            func distance(_ name: String) -> Double {
                let key = boxes[name]!
                return hypot(stick.midX - key.midX, stick.midY - key.midY)
            }
            XCTAssertLessThan(distance("A"), 100)
            XCTAssertLessThan(distance("RT"), 340)
            XCTAssertLessThan(distance("R3"), 100)
            XCTAssertLessThan(distance("Menu"), 125)
            XCTAssertLessThan(boxes["Y"]!.midY, boxes["A"]!.midY)
            XCTAssertLessThan(boxes["X"]!.midX, boxes["B"]!.midX)
            if s.width > s.height {
                let game = CGRect(x: s.width * 0.33, y: 0, width: s.width * 0.34, height: s.height)
                XCTAssertFalse(boxes.values.contains { $0.intersects(game) }, "\(s)")
            }
        }
    }

    func testMirroringUsesTheSafeAreaAndKeepsActionOrder() {
        for s in screens + [DeckPadLayout(width: 880, height: 401, left: 60, right: 0, bottom: 20)] {
            let mirror = s.buttons(mirrored: true)
            XCTAssertEqual(mirror.map(\.name), names)
            let byName = Dictionary(uniqueKeysWithValues: mirror.map { ($0.name, $0) })
            XCTAssertLessThan(byName["D←"]!.x, byName["D↑"]!.x)
            XCTAssertLessThan(byName["D↑"]!.x, byName["D→"]!.x)
            XCTAssertLessThan(byName["D↑"]!.y, byName["D↓"]!.y)
            let opposite = ["D←": "D→", "D→": "D←"]
            for a in s.buttons() {
                let b = byName[opposite[a.name] ?? a.name]!
                XCTAssertEqual((a.x + b.x) * s.width, s.width + max(16, s.left) - max(16, s.right), accuracy: 0.001)
                XCTAssertEqual(a.y, b.y)
                XCTAssertEqual(a.diameter, b.diameter)
            }
        }
    }

    func testNoJumpAcrossTheOldShoulderBreakpointOrDuringWindowResizing() {
        var previous = [CGRect]()
        func check(_ s: DeckPadLayout) {
            let boxes = s.buttons().map { frame($0, in: s) }
            for (a, b) in zip(boxes, previous) {
                XCTAssertLessThan(hypot(a.midX - b.midX, a.midY - b.midY), 2.5, "\(s)")
            }
            previous = boxes
        }
        for height in 320...500 {
            check(.init(width: 852, height: Double(height), left: 59, right: 59, bottom: 21))
        }
        previous = []
        for width in 320...1100 {
            check(.init(width: Double(width), height: 410, top: 24, bottom: 20))
        }
    }

    func testTransientAndCompactWindows() {
        XCTAssertTrue(DeckPadLayout(width: 0, height: 0).buttons().isEmpty)
        XCTAssertTrue(DeckPadLayout(width: .infinity, height: 402).buttons().isEmpty)
        XCTAssertTrue(DeckPadLayout(width: 393, height: 25, bottom: 34).buttons().isEmpty)
        for width in stride(from: 320, through: 1024, by: 13) {
            for height in stride(from: 300, through: 768, by: 17) {
                let s = DeckPadLayout(width: Double(width), height: Double(height), top: 24, bottom: 20)
                let buttons = s.buttons()
                checkToolbar(s, buttons)
                XCTAssertTrue(buttons.allSatisfy {
                    (0.03...0.97).contains($0.x) && (0.03...0.97).contains($0.y) &&
                    (31.999...192).contains($0.diameter)
                }, "\(s)")
                let boxes = buttons.map { frame($0, in: s) }
                for (i, a) in boxes.enumerated() {
                    XCTAssertFalse(boxes[..<i].contains { gap(a, $0) < 4 }, "\(s)")
                }
            }
        }
    }
}
