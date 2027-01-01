// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class PointerTests: XCTestCase {
    typealias Input = DeckPointerRecognizer<Int>
    typealias Event = DeckPointerEvent
    private let a = CGPoint(x: 100, y: 100)
    private let b = CGPoint(x: 200, y: 100)

    func testTapsAreImmediateAtTheOriginalPointAndDoubleTapNeedsNoTimeout() {
        for style in [DeckPointerStyle.rts, .crpg, .novel, .cards, .builder, .adventure] {
            var g = Input(.preset(style))
            for n in 0...1 {
                let time = Double(n) / 10
                XCTAssertEqual(g.begin(n, at: a, time: time), [])
                XCTAssertEqual(g.move([n: CGPoint(x: 103, y: 99)]), [])
                XCTAssertEqual(g.end(n, time: time + 0.08),
                               [.button(0, down: true, at: a), .button(0, down: false, at: a)])
                XCTAssertEqual(g.end(n, time: time + 0.1), [])
                XCTAssertEqual(g.hold(at: 200), [])
                XCTAssertFalse(g.active)
            }
        }
    }

    func testBoxStartsAtTheDownPointAndHoldingDoesNotLeakALeftClick() {
        var g = Input(.preset(.rts))
        XCTAssertEqual(g.begin(1, at: a, time: 1), [])
        XCTAssertEqual(g.move([1: b]), [.button(0, down: true, at: a), .point(b)])
        XCTAssertEqual(g.hold(at: 2), [])
        XCTAssertEqual(g.cancel(), [.button(0, down: false, at: b)])
        XCTAssertEqual(g.end(1, time: 3), [])
        XCTAssertEqual(g.begin(2, at: b, time: 4), [])
        let deadline = g.deadline!
        XCTAssertEqual(g.hold(at: deadline - 0.001), [])
        XCTAssertEqual(g.hold(at: deadline), [.button(1, down: true, at: b)])
        XCTAssertEqual(g.hold(at: deadline + 0.1), [])
        XCTAssertEqual(g.move([2: a]), [.point(a)])
        XCTAssertEqual(g.end(2, time: 6), [.button(1, down: false, at: a)])
        // A delayed timer must not turn a long press into a tap.
        XCTAssertEqual(g.begin(3, at: a, time: 7), [])
        XCTAssertEqual(g.end(3, time: 9), [.button(1, down: true, at: a), .button(1, down: false, at: a)])
    }

    func testTwoFingerCommandUsesFirstFingerAndNoTrailingTap() {
        for first in [1, 2] {
            var g = Input(.preset(.rts))
            XCTAssertEqual(g.begin(1, at: a, time: 1), [])
            XCTAssertEqual(g.begin(2, at: b, time: 1.04), [])
            XCTAssertNil(g.deadline)
            XCTAssertEqual(g.hold(at: 1.5), [])
            XCTAssertEqual(g.end(first, time: 1.18),
                           [.button(1, down: true, at: a), .button(1, down: false, at: a)])
            XCTAssertEqual(g.move([3 - first: .zero]), [])
            XCTAssertEqual(g.end(3 - first, time: 1.24), [])
            XCTAssertFalse(g.active)
        }
    }

    func testHoverAndCameraPanDoNotIssueCommandsAndReverseCleanly() {
        var g = Input(.preset(.crpg))
        XCTAssertEqual(g.begin(1, at: a, time: 1), [])
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.end(1, time: 2), [])
        XCTAssertEqual(g.begin(1, at: a, time: 3), [])
        XCTAssertEqual(g.begin(2, at: b, time: 3), [])
        func pan(_ x: Int, _ y: Int) -> [Event] {
            g.move([1: CGPoint(x: 100 + x, y: 100 + y), 2: CGPoint(x: 200 + x, y: 100 + y)])
        }
        XCTAssertEqual(pan(35, 0), [.key(0x41, down: true)])
        XCTAssertEqual(pan(36, 1), [])
        XCTAssertEqual(pan(36, 35), [.key(0x57, down: true)])
        XCTAssertEqual(pan(-27, 28), [.key(0x41, down: false), .key(0x44, down: true)])
        XCTAssertEqual(pan(2, 0), [.key(0x44, down: false), .key(0x57, down: false)])
        XCTAssertEqual(pan(-5, -25), [.key(0x53, down: true)])
        XCTAssertEqual(g.end(1, time: 4), [.key(0x53, down: false)])
        XCTAssertEqual(g.end(2, time: 4), [])
    }

    func testPinchLocksOutPanAndCarriesSlowMovement() {
        var map = DeckPointerMap.preset(.rts)
        map.wheelStep = 20
        for reverse in [true, false] {
            map.reverse = reverse
            var g = Input(map)
            _ = g.begin(1, at: a, time: 1)
            _ = g.begin(2, at: b, time: 1)
            let mid = CGPoint(x: 150, y: 100)
            for r in 1...9 {
                XCTAssertEqual(g.move([1: CGPoint(x: 100-r, y: 100), 2: CGPoint(x: 200+r, y: 100)]), [])
            }
            XCTAssertEqual(g.move([1: CGPoint(x: 90, y: 130), 2: CGPoint(x: 210, y: 130)]),
                           [.wheel(reverse ? -1 : 1, at: mid)])
            XCTAssertEqual(g.move([1: a, 2: b]), [.wheel(reverse ? 1 : -1, at: mid)])
            XCTAssertEqual(g.end(1, time: 3), [])
            XCTAssertEqual(g.end(2, time: 4), [])
        }
    }

    func testParallelPanCanArriveOneFingerAtATime() {
        for style in [DeckPointerStyle.rts, .crpg] {
            let key: Int32 = style == .rts ? 0x25 : 0x41
            for pinch in [true, false] {
                for dx in [12, 24, 40] {
                    var map = DeckPointerMap.preset(style)
                    map.pinch = pinch
                    var g = Input(map)
                    _ = g.begin(1, at: a, time: 1)
                    _ = g.begin(2, at: b, time: 1)
                    XCTAssertEqual(g.move([1: CGPoint(x: 100 + dx, y: 100)]), [])
                    XCTAssertEqual(g.move([2: CGPoint(x: 200 + dx, y: 100)]), [.key(key, down: true)])
                    XCTAssertEqual(g.move([1: CGPoint(x: 100 + dx * 2, y: 100)]), [])
                    XCTAssertEqual(g.move([2: CGPoint(x: 200 + dx * 2, y: 100)]), [])
                    XCTAssertEqual(g.end(2, time: 1.25), [.key(key, down: false)])
                    XCTAssertEqual(g.end(1, time: 1.3), [])
                }
            }
        }
    }

    func testOneSidedPinchEndsOnceOrCancelsWithoutATap() {
        for pinch in [true, false] {
            var map = DeckPointerMap.preset(.crpg)
            map.pinch = pinch
            let step: [Event] = pinch ? [.wheel(1, at: CGPoint(x: 150, y: 100))] : []
            var g = Input(map)
            for finish in ["cancel", "end", "move"] {
                _ = g.begin(1, at: a, time: 1)
                _ = g.begin(2, at: b, time: 1)
                XCTAssertEqual(g.move([2: CGPoint(x: 224, y: 100)]), [])
                if finish == "cancel" {
                    XCTAssertEqual(g.cancel(), [])
                } else {
                    if finish == "move" { XCTAssertEqual(g.move([2: CGPoint(x: 230, y: 100)]), step) }
                    XCTAssertEqual(g.end(1, time: 1.2), finish == "end" ? step : [])
                    XCTAssertEqual(g.end(2, time: 1.3), [])
                }
            }
        }
    }

    func testNovelContinuousScrollFollowsSingleSwipeAndHonorsReverse() {
        for reverse in [true, false] {
            var map = DeckPointerMap.preset(.novel)
            map.reverse = reverse
            for dy in [-74, 74] {
                let sign: Int32 = dy < 0 ? 1 : -1
                let p = CGPoint(x: 100, y: 100 + dy)
                let q = CGPoint(x: 200, y: 100 + dy)
                var g = Input(map)
                _ = g.begin(1, at: a, time: 1)
                XCTAssertEqual(g.move([1: p]), [])
                XCTAssertEqual(g.end(1, time: 1.3), [.wheel(sign, at: a)])
                _ = g.begin(1, at: a, time: 2)
                _ = g.begin(2, at: b, time: 2.1)
                XCTAssertEqual(g.move([1: p, 2: q]),
                               [.wheel((reverse ? -2 : 2) * sign, at: CGPoint(x: 150, y: 100))])
                XCTAssertEqual(g.end(2, time: 2.3), [])
                XCTAssertEqual(g.end(1, time: 2.4), [])
            }
        }
    }

    func testCardsInspectWithoutPlayingAndDragFromTheCard() {
        var g = Input(.preset(.cards))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.hold(at: 1.4), [.point(a)])
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.end(1, time: 2), [])
        _ = g.begin(1, at: a, time: 3)
        XCTAssertEqual(g.move([1: b]), [.button(0, down: true, at: a), .point(b)])
        XCTAssertEqual(g.end(1, time: 4), [.button(0, down: false, at: b)])
        _ = g.begin(1, at: a, time: 5)
        _ = g.begin(2, at: b, time: 5)
        XCTAssertEqual(g.end(2, time: 5.1), [.button(1, down: true, at: a), .button(1, down: false, at: a)])
        XCTAssertEqual(g.end(1, time: 5.2), [])
    }

    func testBuilderPanAndZoomNeverPlaceOrLeaveMiddlePressed() {
        var g = Input(.preset(.builder))
        let center = CGPoint(x: 150, y: 100), next = CGPoint(x: 150, y: 145)
        _ = g.begin(1, at: a, time: 1)
        _ = g.begin(2, at: b, time: 1)
        XCTAssertEqual(g.move([1: CGPoint(x: 100, y: 145), 2: CGPoint(x: 200, y: 145)]),
                       [.button(2, down: true, at: center), .point(next)])
        XCTAssertEqual(g.end(2, time: 1.2), [.button(2, down: false, at: next)])
        XCTAssertEqual(g.end(1, time: 1.3), [])
        _ = g.begin(1, at: a, time: 2)
        _ = g.begin(2, at: b, time: 2)
        XCTAssertEqual(g.move([1: CGPoint(x: 80, y: 100), 2: CGPoint(x: 220, y: 100)]), [.wheel(1, at: center)])
        XCTAssertEqual(g.cancel(), [])
        _ = g.begin(1, at: a, time: 3)
        XCTAssertEqual(g.move([1: b]), [.button(0, down: true, at: a), .point(b)])
        XCTAssertEqual(g.cancel(), [.button(0, down: false, at: b)])
    }

    func testPointAndClickInspectsWithoutClickingAndEscapesOnlyOnTwoFingerTap() {
        var g = Input(.preset(.adventure))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.end(1, time: 1.2), [])
        _ = g.begin(1, at: a, time: 2)
        _ = g.begin(2, at: b, time: 2)
        XCTAssertEqual(g.end(1, time: 2.1), [.key(0x1B, down: true), .key(0x1B, down: false)])
        XCTAssertEqual(g.end(2, time: 2.2), [])
    }

    func testCardsAndAdventureScrollWithoutPinchOrTrailingCommands() {
        for style in [DeckPointerStyle.cards, .adventure] {
            var g = Input(.preset(style))
            _ = g.begin(1, at: a, time: 1)
            _ = g.begin(2, at: b, time: 1)
            XCTAssertEqual(g.move([1: CGPoint(x: 100, y: 70), 2: CGPoint(x: 200, y: 70)]),
                           [.wheel(-1, at: CGPoint(x: 150, y: 100))])
            XCTAssertEqual(g.end(1, time: 1.2), [])
            XCTAssertEqual(g.end(2, time: 1.3), [])
            _ = g.begin(1, at: a, time: 2)
            _ = g.begin(2, at: b, time: 2)
            XCTAssertEqual(g.move([1: CGPoint(x: 70, y: 100), 2: CGPoint(x: 230, y: 100)]), [])
            XCTAssertEqual(g.end(2, time: 2.2), [])
            XCTAssertEqual(g.end(1, time: 2.3), [])
        }
    }

    func testListScrollingCanFollowYourFingerWithoutInvertingPinch() throws {
        for style in [DeckPointerStyle.cards, .adventure, .inventory] {
            var map = DeckPointerMap.preset(style)
            XCTAssertTrue(map.scrollsWithFinger)
            XCTAssertFalse(map.reverse)
            map.pinch = true
            for reverse in [false, true] {
                var g = Input(map)
                _ = g.begin(1, at: a, time: 1)
                _ = g.begin(2, at: b, time: 1)
                let half = CGFloat(map.wheelStep) / 2
                let zoom = g.move([1: CGPoint(x: 100 - half, y: 100), 2: CGPoint(x: 200 + half, y: 100)])
                XCTAssertEqual(zoom, [.wheel(reverse ? -1 : 1, at: CGPoint(x: 150, y: 100))])
                _ = g.cancel()
                _ = g.begin(1, at: a, time: 2)
                let p = CGPoint(x: 100, y: 100 - map.wheelStep)
                if style == .inventory {
                    XCTAssertEqual(g.move([1: p]), [.wheel(-1, at: a)])
                } else {
                    _ = g.begin(2, at: b, time: 2)
                    XCTAssertEqual(g.move([1: p, 2: CGPoint(x: 200, y: p.y)]), [.wheel(-1, at: CGPoint(x: 150, y: 100))])
                }
                map.reverseZoom()
                XCTAssertTrue(map.scrollsWithFinger)
                XCTAssertEqual(map, try JSONDecoder().decode(DeckPointerMap.self, from: JSONEncoder().encode(map)))
            }
            map.pinch = false
            XCTAssertEqual(map, .preset(style))
        }
    }

    func testPreviousSharedWheelSettingSurvivesAnIndependentEdit() throws {
        var old = DeckPointerMap.preset(.novel)
        old.reverse = true
        let storage = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: storage, as: UTF8.self).contains("naturalScroll"))
        var restored = try JSONDecoder().decode(DeckPointerMap.self, from: storage)
        XCTAssertTrue(restored.scrollsWithFinger)
        restored.scrollsWithFinger = false
        XCTAssertTrue(restored.reverse)
        XCTAssertFalse(restored.scrollsWithFinger)
        restored.scrollsWithFinger = true
        XCTAssertEqual(restored, old)
    }

    func testGridSwipesPulseOnceAndIgnoreTapsHoldsJitterAndCancellation() {
        var g = Input(.preset(.grid))
        let cases: [(Int, Int, Int32)] = [(-80, 1, 0x25), (1, -80, 0x26), (80, -1, 0x27), (-1, 80, 0x28)]
        for (x, y, key) in cases {
            _ = g.begin(1, at: a, time: 1)
            XCTAssertEqual(g.move([1: CGPoint(x: 100 + x, y: 100 + y)]), [])
            XCTAssertEqual(g.move([1: CGPoint(x: 100 + x * 2, y: 100 + y * 2)]), [])
            XCTAssertEqual(g.end(1, time: 1.5), [.key(key, down: true), .key(key, down: false)])
        }
        for dx in [0, 5, 25] {
            _ = g.begin(1, at: a, time: 2)
            XCTAssertEqual(g.move([1: CGPoint(x: 100 + dx, y: 100)]), [])
            XCTAssertEqual(g.end(1, time: 2.2), [])
        }
        _ = g.begin(1, at: a, time: 3)
        XCTAssertEqual(g.hold(at: 4), [])
        XCTAssertEqual(g.end(1, time: 4.2), [])
        _ = g.begin(1, at: a, time: 5)
        XCTAssertEqual(g.move([1: b]), [])
        XCTAssertEqual(g.cancel(), [])
        XCTAssertEqual(g.end(1, time: 5.1), [])
        _ = g.begin(1, at: a, time: 6)
        _ = g.begin(2, at: b, time: 6)
        XCTAssertEqual(g.end(2, time: 6.1), [.key(0x0D, down: true), .key(0x0D, down: false)])
        XCTAssertEqual(g.end(1, time: 6.2), [])
    }

    func testRestoringNoActionReturnsToPresetHelp() throws {
        var profile = DeckPointerProfile()
        profile.style = .novel
        let original = profile
        profile.map[.left] = .off
        XCTAssertEqual(profile, original)
        profile.map.bind(.left, to: .init(key: 0x31, modifier: .control))
        profile.map[.left] = .off
        XCTAssertTrue(profile.map.sameActions(as: .preset(.novel)))
        XCTAssertEqual(profile, original)
        profile.map[.tap] = .off
        let saved = DeckPointerProfile.load(try JSONEncoder().encode(profile))
        XCTAssertEqual(saved.map[.tap], .off)
        XCTAssertNotEqual(saved, original)
    }

    func testNovelSwipesFireOnceOnReleaseOrNotAtAll() {
        var g = Input(.preset(.novel))
        for dy in [-80, -25, 16, 120] {
            _ = g.begin(1, at: a, time: 1)
            XCTAssertEqual(g.move([1: CGPoint(x: 105, y: 100 + dy)]), [])
            XCTAssertEqual(g.move([1: CGPoint(x: 108, y: 100 + dy)]), [])
            let expected: [Event] = abs(dy) < 26 ? [] : [.wheel(dy < 0 ? 1 : -1, at: a)]
            XCTAssertEqual(g.end(1, time: 2), expected)
        }
        _ = g.begin(1, at: a, time: 3)
        _ = g.move([1: b])
        XCTAssertEqual(g.end(1, time: 4), []) // unbound horizontal swipe, never advance
        _ = g.begin(1, at: a, time: 5)
        _ = g.begin(2, at: b, time: 5)
        XCTAssertEqual(g.end(2, time: 5.1), [.key(0x20, down: true), .key(0x20, down: false)])
        XCTAssertEqual(g.end(1, time: 5.2), [])
        _ = g.begin(1, at: a, time: 6)
        _ = g.begin(2, at: b, time: 6)
        XCTAssertEqual(g.move([1: .zero, 2: CGPoint(x: 300, y: 0)]), [])
        XCTAssertEqual(g.end(2, time: 6.2), []) // pinch is disabled, no fallback tap
        XCTAssertEqual(g.end(1, time: 6.3), [])
    }

    func testExtraFingersAndCancellationBalanceAllOutputs() {
        var map = DeckPointerMap.preset(.rts)
        map[.hold] = .shiftRight
        var g = Input(map)
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.hold(at: 2), [.key(0x10, down: true), .button(1, down: true, at: a)])
        XCTAssertEqual(g.begin(2, at: b, time: 3), [.button(1, down: false, at: a), .key(0x10, down: false)])
        XCTAssertEqual(g.begin(3, at: a, time: 4), [])
        XCTAssertEqual(g.cancel(), [])
        XCTAssertEqual(g.end(1, time: 5), [])
        _ = g.begin(2, at: a, time: 6)
        _ = g.move([2: b])
        XCTAssertEqual(g.move([2: CGPoint(x: CGFloat.nan, y: 99)]), [.button(0, down: false, at: b)])
        XCTAssertFalse(g.active)
    }

    func testIndependentEditsSurviveReloadResetAndInvalidInput() throws {
        var profile = DeckPointerProfile()
        XCTAssertFalse(profile.keepPad)
        profile.style = .novel
        XCTAssertTrue(profile.keepPad)
        profile.keepPad = false
        profile.map[.left] = .pageUp
        profile.map.holdMS = 1
        profile.map.threshold = 3000
        profile.map.wheelStep = -20
        profile.map[.tap] = .wasd
        profile.style = .rts
        profile.map[.twoTap] = .shiftRight
        let saved = try JSONEncoder().encode(profile)
        var copy = DeckPointerProfile.load(saved)
        XCTAssertEqual(copy, profile)
        XCTAssertEqual(copy.map[.twoTap], .shiftRight)
        copy.reset()
        XCTAssertEqual(copy.map, .preset(.rts))
        copy.style = .novel
        XCTAssertEqual(copy.map[.left], .pageUp)
        XCTAssertEqual(copy.map[.tap], .off)
        XCTAssertEqual(copy.map.holdMS, 200)
        XCTAssertEqual(copy.map.threshold, 24)
        XCTAssertEqual(copy.map.wheelStep, 8)
        XCTAssertFalse(copy.keepPad)
        XCTAssertEqual(DeckPointerProfile.load(Data([0xFF])), DeckPointerProfile())
    }

    func testReboundLettersFunctionKeysAndModifiersBalanceOnCancel() throws {
        for key in DeckPointerShortcut.supported {
            var map = DeckPointerMap.preset(.novel)
            map.bind(.left, to: .init(key: key, modifier: .control))
            map.bind(.hold, to: .init(key: key, modifier: .shift))
            map.bind(.twoDrag, to: .init(key: key))
            map.bind(.tap, to: .init(key: -1))
            XCTAssertEqual(map[.twoDrag], .scroll)
            XCTAssertEqual(map[.tap], .left)
            let saved = try JSONEncoder().encode(map)
            var g = Input(try JSONDecoder().decode(DeckPointerMap.self, from: saved))
            _ = g.begin(1, at: b, time: 1)
            XCTAssertEqual(g.move([1: a]), [])
            XCTAssertEqual(g.end(1, time: 1.3), [.key(0x11, down: true), .key(key, down: true),
                                               .key(key, down: false), .key(0x11, down: false)])
            _ = g.begin(2, at: a, time: 3)
            XCTAssertEqual(g.hold(at: 4), [.key(0x10, down: true), .key(key, down: true)])
            XCTAssertEqual(g.cancel(), [.key(key, down: false), .key(0x10, down: false)])
            XCTAssertEqual(g.cancel(), [])
            map[.left] = .off
            XCTAssertNil(map.shortcut(.left))
        }
    }

    func testTwoFingerRestOrRotationDoesNotBecomeACommand() {
        for rotate in [false, true] {
            var g = Input(.preset(.novel))
            _ = g.begin(1, at: a, time: 1)
            _ = g.begin(2, at: b, time: 1.05)
            if rotate {
                XCTAssertEqual(g.move([1: CGPoint(x: 150, y: 50), 2: CGPoint(x: 150, y: 150)]), [])
                XCTAssertEqual(g.move([1: a, 2: b]), [])
            }
            XCTAssertEqual(g.end(2, time: rotate ? 1.25 : 2), [])
            XCTAssertEqual(g.end(1, time: 3), [])
            XCTAssertFalse(g.active)
        }
    }

    func testSharedPressEdgesOnlyReachTheGuestOnce() {
        var holds = DeckPointerHolds()
        for code: Int32 in [0x10, 0x41, -2, -8, -32] {
            XCTAssertFalse(holds.edge(code, down: false))
            XCTAssertTrue(holds.edge(code, down: true))
            XCTAssertFalse(holds.edge(code, down: true))
            XCTAssertFalse(holds.edge(code, down: false))
            XCTAssertTrue(holds.edge(code, down: false))
            XCTAssertFalse(holds.edge(code, down: false))
        }
    }

    func testAdditiveBoxSelectionAndCameraInversionAreIndependent() {
        var map = DeckPointerMap.preset(.rts)
        map[.drag] = .shiftLeft
        map.reversePan = true
        var g = Input(map)
        _ = g.begin(1, at: a, time: 0)
        XCTAssertEqual(g.move([1: b]), [.key(0x10, down: true), .button(0, down: true, at: a), .point(b)])
        XCTAssertEqual(g.cancel(), [.button(0, down: false, at: b), .key(0x10, down: false)])
        _ = g.begin(1, at: a, time: 1)
        _ = g.begin(2, at: b, time: 1)
        XCTAssertEqual(g.move([1: b, 2: CGPoint(x: 300, y: 100)]), [.key(0x27, down: true)])
        XCTAssertEqual(g.end(1, time: 2), [.key(0x27, down: false)])
        XCTAssertEqual(g.end(2, time: 2), [])
        XCTAssertEqual(DeckPointerMap.preset(.rts)[.drag], .left)
        XCTAssertFalse(DeckPointerMap.preset(.rts).reversePan)
    }
}

extension PointerTests {
    func testTacticsUsesMiddleDragAndDistinctTwoFingerCommands() {
        var g = Input(.preset(.tactics))
        _ = g.begin(1, at: a, time: 0)
        XCTAssertEqual(g.move([1: b]), [.button(2, down: true, at: a), .point(b)])
        XCTAssertEqual(g.end(1, time: 0.5), [.button(2, down: false, at: b)])
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.hold(at: 1.6), [.point(a)])
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.cancel(), [])
        let cases: [(Int, Int, Int32)] = [(-50, 0, 0x51), (50, 0, 0x45), (0, -50, 9), (0, 50, 27)]
        for (dx, dy, key) in cases {
            _ = g.begin(1, at: a, time: 2)
            _ = g.begin(2, at: b, time: 2.01)
            XCTAssertEqual(g.move([1: CGPoint(x: 100 + dx, y: 100 + dy),
                                   2: CGPoint(x: 200 + dx, y: 100 + dy)]), [])
            XCTAssertEqual(g.end(2, time: 2.2), [.key(key, down: true), .key(key, down: false)])
            XCTAssertEqual(g.end(1, time: 2.3), [])
        }
        _ = g.begin(1, at: a, time: 3)
        _ = g.begin(2, at: b, time: 3.01)
        XCTAssertEqual(g.move([1: CGPoint(x: 78, y: 100), 2: CGPoint(x: 222, y: 100)]),
                       [.wheel(2, at: CGPoint(x: 150, y: 100))])
        XCTAssertEqual(g.cancel(), [])
    }

    func testClickToMoveHoldsAndReleasesBothMouseButtons() {
        var g = Input(.preset(.action))
        _ = g.begin(1, at: a, time: 0)
        XCTAssertEqual(g.hold(at: 0.2), [.button(0, down: true, at: a)])
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.cancel(), [.button(0, down: false, at: b)])
        _ = g.begin(1, at: a, time: 1)
        _ = g.begin(2, at: b, time: 1.02)
        let next = CGPoint(x: 100, y: 160)
        XCTAssertEqual(g.move([1: CGPoint(x: 100, y: 160), 2: CGPoint(x: 200, y: 160)]),
                       [.button(1, down: true, at: a), .point(next)])
        XCTAssertEqual(g.end(1, time: 1.2), [.button(1, down: false, at: next)])
        XCTAssertEqual(g.end(2, time: 1.3), [])
    }

    func testSurvivorMovementAfterRestRecentersAndStops() {
        for (keys, right, up, left) in [(DeckPointerAction.moveWASD, Int32(68), Int32(87), Int32(65)),
                                        (.moveArrows, 0x27, 0x26, 0x25)] {
            var map = DeckPointerMap.preset(.survival)
            map[.drag] = keys
            XCTAssertFalse(map.usesCameraKeys)
            var g = Input(map)
            _ = g.begin(1, at: a, time: 1)
            XCTAssertEqual(g.hold(at: 2), [])
            XCTAssertNil(g.deadline)
            XCTAssertEqual(g.move([1: CGPoint(x: 105, y: 100)]), [])
            XCTAssertEqual(g.move([1: b]), [.key(right, down: true)])
            XCTAssertEqual(g.move([1: CGPoint(x: 150, y: 50)]), [.key(up, down: true)])
            XCTAssertEqual(g.move([1: CGPoint(x: 50, y: 50)]), [.key(right, down: false), .key(left, down: true)])
            XCTAssertEqual(g.move([1: a]), [.key(left, down: false), .key(up, down: false)])
            XCTAssertEqual(g.end(1, time: 3), [])
            _ = g.begin(1, at: a, time: 4)
            XCTAssertEqual(g.move([1: b]), [.key(right, down: true)])
            XCTAssertEqual(g.cancel(), [.key(right, down: false)])
            _ = g.begin(1, at: a, time: 5)
            XCTAssertEqual(g.end(1, time: 6), [])
        }
    }

    func testAnotherFingerCannotStealAnActiveMovementDrag() {
        var g = Input(.preset(.survival))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.move([1: b]), [.key(68, down: true)])
        XCTAssertEqual(g.begin(2, at: .zero, time: 1.2), [])
        XCTAssertEqual(g.move([2: b]), [])
        XCTAssertEqual(g.move([1: CGPoint(x: 100, y: 0)]), [.key(68, down: false), .key(87, down: true)])
        XCTAssertEqual(g.end(2, time: 1.3), [])
        XCTAssertTrue(g.active)
        XCTAssertEqual(g.begin(3, at: .zero, time: 1.4), [])
        XCTAssertEqual(g.end(1, time: 1.5), [.key(87, down: false)])
        XCTAssertFalse(g.active)
        XCTAssertEqual(g.end(3, time: 1.6), [])
    }

    func testInventoryScrollNeverPicksUpAnItemUntilHeld() {
        var g = Input(.preset(.inventory))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.move([1: CGPoint(x: 102, y: 36)]), [.wheel(-2, at: a)])
        XCTAssertEqual(g.hold(at: 2), [])
        XCTAssertEqual(g.end(1, time: 2.1), [])
        _ = g.begin(1, at: a, time: 3)
        XCTAssertEqual(g.hold(at: 3.5), [.button(0, down: true, at: a)])
        XCTAssertEqual(g.move([1: b]), [.point(b)])
        XCTAssertEqual(g.end(1, time: 4), [.button(0, down: false, at: b)])
    }

    func testRestBeforePuzzleSwipeAndAmbiguousDiagonals() {
        var g = Input(.preset(.grid))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.hold(at: 2), [])
        XCTAssertEqual(g.move([1: b]), [])
        XCTAssertEqual(g.end(1, time: 2.3), [.key(39, down: true), .key(39, down: false)])
        _ = g.begin(1, at: a, time: 3)
        _ = g.move([1: CGPoint(x: 165, y: 170)])
        XCTAssertEqual(g.end(1, time: 3.2), [])

        var t = Input(.preset(.tactics))
        _ = t.begin(1, at: a, time: 4)
        _ = t.begin(2, at: b, time: 4)
        _ = t.move([1: CGPoint(x: 150, y: 151), 2: CGPoint(x: 250, y: 151)])
        XCTAssertEqual(t.end(1, time: 4.2), [])
        XCTAssertEqual(t.end(2, time: 4.3), [])
    }

    func testMovementDoesNotChatterAtTheCenterOrDiagonalBoundary() {
        var g = Input(.preset(.survival))
        _ = g.begin(1, at: a, time: 1)
        XCTAssertEqual(g.move([1: b]), [.key(68, down: true)])
        XCTAssertEqual(g.move([1: CGPoint(x: 200, y: 58)]), [])
        XCTAssertEqual(g.move([1: CGPoint(x: 200, y: 45)]), [.key(87, down: true)])
        XCTAssertEqual(g.move([1: CGPoint(x: 200, y: 61)]), [])
        XCTAssertEqual(g.move([1: CGPoint(x: 200, y: 77)]), [.key(87, down: false)])
        XCTAssertEqual(g.move([1: CGPoint(x: 103, y: 103)]), [.key(68, down: false)])
        XCTAssertEqual(g.move([1: CGPoint(x: 94, y: 100)]), [])
        XCTAssertEqual(g.end(1, time: 2), [])
    }

    func testCustomCopyPreservesSourceAndRestoresAcrossRelaunch() throws {
        var p = DeckPointerProfile()
        p.copyToCustom()
        XCTAssertEqual(p.style, .standard)
        p.style = .custom
        XCTAssertEqual(p.map[.tap], .left)
        XCTAssertEqual(p.map[.drag], .off)
        p.map[.drag] = .moveArrows
        p.style = .tactics
        p.map.threshold = 19
        p.map.bind(.left, to: .init(key: 0x46, modifier: .control))
        let source = p.map
        p.copyToCustom()
        XCTAssertEqual(p.style, .custom)
        XCTAssertEqual(p.map, source)
        p.map.holdMS = 800
        XCTAssertEqual(p.map(for: .tactics), source)
        var reloaded = DeckPointerProfile.load(try JSONEncoder().encode(p))
        XCTAssertEqual(reloaded, p)
        reloaded.copyToCustom()
        XCTAssertEqual(reloaded, p)
        reloaded.reset()
        XCTAssertEqual(reloaded.map, .preset(.custom))
        XCTAssertEqual(reloaded.map(for: .tactics), source)
    }
}
