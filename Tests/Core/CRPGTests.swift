// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class CRPGTests: XCTestCase {
    typealias Input = DeckPointerRecognizer<Int>
    let item = CGPoint(x: 200, y: 180)
    let slot = CGPoint(x: 430, y: 374)

    func testFineAimIgnoresJitterKeepsSlowMotionAndClutchesUntilLift() {
        var aim = DeckCRPGAim(at: item)
        XCTAssertNil(aim.move(to: CGPoint(x: 196, y: 185)))
        XCTAssertFalse(aim.adjusting)
        XCTAssertNil(aim.move(to: CGPoint(x: 192, y: 180)))
        XCTAssertTrue(aim.adjusting)
        var steps = CGPoint.zero
        for n in 1...80 {
            if let delta = aim.move(to: CGPoint(x: 192 - Double(n) / 4, y: 180 + Double(n) / 8)) {
                steps.x += delta.x
                steps.y += delta.y
            }
        }
        XCTAssertEqual(steps, CGPoint(x: -10, y: 5))
        XCTAssertEqual(aim.move(to: item), CGPoint(x: 14, y: -5))
        XCTAssertTrue(aim.adjusting)
        XCTAssertNil(aim.move(to: CGPoint(x: CGFloat.infinity, y: 1)))
        XCTAssertNil(aim.move(to: item))
    }

    func testItemInspectionContextAndDragAreExclusive() {
        var input = Input(.preset(.crpg))
        for trial in 0...3 {
            XCTAssertEqual(input.begin(1, at: item, time: 4), [])
            XCTAssertEqual(input.hold(at: 4.5), [.point(item)])
            XCTAssertEqual(input.move([1: CGPoint(x: 205, y: 178)]), [])
            switch trial {
            case 0:
                XCTAssertEqual(input.end(1, time: 5), [
                    .button(1, down: true, at: item), .button(1, down: false, at: item)])
            case 1:
                XCTAssertEqual(input.cancel(), [])
            default:
                XCTAssertEqual(input.move([1: slot], time: 4.6), [.button(0, down: true, at: item)])
                guard case let .point(first) = input.hold(at: 4.66).first else { return XCTFail("Missing pickup") }
                XCTAssertEqual(hypot(first.x - item.x, first.y - item.y), 5, accuracy: 0.001)
                XCTAssertEqual(input.hold(at: 4.75), [.point(slot)])
                let release = trial == 2 ? input.end(1, time: 5) : input.cancel()
                XCTAssertEqual(release, [.button(0, down: false, at: slot)])
            }
            XCTAssertEqual(input.end(1, time: 5), [])
        }
        // The cursor can stay over a spell target indefinitely without committing.
        _ = input.begin(1, at: item, time: 7)
        XCTAssertEqual(input.move([1: slot]), [.point(slot)])
        XCTAssertEqual(input.hold(at: 8), [])
        XCTAssertEqual(input.end(1, time: 10), [])
        _ = input.begin(1, at: slot, time: 11)
        _ = input.hold(at: 12)
        XCTAssertEqual(input.begin(2, at: item, time: 12), [])
        XCTAssertEqual(input.end(2, time: 13), [])
        XCTAssertEqual(input.end(1, time: 13), [])
    }

    func testLateTimerUsesTouchTimeToSeparateAimFromItemDrag() {
        var input = Input(.preset(.crpg))
        _ = input.begin(1, at: item, time: 2)
        XCTAssertEqual(input.move([1: slot], time: 2.39), [.point(slot)])
        XCTAssertEqual(input.end(1, time: 3), [])
        _ = input.begin(2, at: item, time: 4)
        XCTAssertEqual(input.move([2: slot], time: 4.41), [
            .point(item), .button(0, down: true, at: item)])
        XCTAssertEqual(input.end(2, time: 4.44), [.point(slot), .button(0, down: false, at: slot)])
        XCTAssertNil(input.deadline)
    }

    func testCrossingAdjacentSlotsDoesNotChangePickupOrReplayThePath() throws {
        var input = Input(.preset(.crpg))
        for cancel in [false, true] {
            _ = input.begin(1, at: item, time: 0)
            _ = input.hold(at: 0.41)
            XCTAssertEqual(input.move([1: CGPoint(x: 217, y: 180)], time: 0.5),
                           [.button(0, down: true, at: item)])
            let due = try XCTUnwrap(input.deadline)
            XCTAssertEqual(input.move([1: CGPoint(x: 236, y: 180)], time: 0.53), [])
            XCTAssertEqual(input.move([1: slot], time: 0.54), [])
            XCTAssertEqual(input.deadline, due)
            if cancel {
                XCTAssertEqual(input.cancel(), [.button(0, down: false, at: item)])
            } else {
                XCTAssertEqual(input.hold(at: due), [.point(CGPoint(x: 205, y: 180))])
                let next = try XCTUnwrap(input.deadline)
                XCTAssertGreaterThan(next, due)
                XCTAssertEqual(input.hold(at: next), [.point(slot)])
                XCTAssertNil(input.deadline)
                XCTAssertEqual(input.move([1: item], time: 0.67), [.point(item)])
                XCTAssertEqual(input.end(1, time: 0.7), [.button(0, down: false, at: item)])
            }
            XCTAssertEqual(input.hold(at: 1), [])
        }
    }

    func testFastPartyTransferPicksUpAtSourceAndAlwaysReleases() throws {
        let gold = CGPoint(x: 514, y: 493), portrait = CGPoint(x: 35, y: 563)
        let first = CGPoint(x: 509, y: 493)
        for cancel in [false, true] {
            var input = Input(.preset(.crpg))
            _ = input.begin(1, at: gold, time: 0)
            _ = input.hold(at: 0.42)
            XCTAssertEqual(input.move([1: CGPoint(x: 483, y: 493)], time: 0.56),
                           [.button(0, down: true, at: gold)])
            XCTAssertEqual(input.move([1: CGPoint(x: 409, y: 508)], time: 0.62), [.point(first)])
            XCTAssertNotNil(input.deadline)
            XCTAssertEqual(input.move([1: portrait], time: 0.65), [])
            if cancel {
                XCTAssertEqual(input.cancel(), [.button(0, down: false, at: first)])
            } else {
                XCTAssertEqual(input.end(1, time: 0.66), [.point(portrait), .button(0, down: false, at: portrait)])
            }
            XCTAssertNil(input.deadline)
            XCTAssertEqual(input.hold(at: 1), [])
        }
    }

    func testTwistAcrossAngleSeamStopsAtRestAndCanReverse() throws {
        for direction in [DeckPointerMap.Twist.qe, .eq] {
            for order in [[1, 2], [2, 1]] {
                var map = DeckPointerMap.preset(.crpg)
                map.twist = direction
                var input = Input(map)
                let cw: Int32 = direction == .qe ? 69 : 81, ccw: Int32 = cw == 69 ? 81 : 69
                func pair(_ angle: Double) -> [Int: CGPoint] {
                    let x = 80 * cos(angle), y = 80 * sin(angle)
                    return [1: CGPoint(x: 220 - x, y: 205 - y), 2: CGPoint(x: 220 + x, y: 205 + y)]
                }
                for id in order { _ = input.begin(id, at: pair(-0.04)[id]!, time: 0) }
                XCTAssertEqual(input.move(pair(0.16), time: 0.1), [.key(cw, down: true)])
                let first = try XCTUnwrap(input.deadline)
                XCTAssertEqual(input.move(pair(0.23), time: 0.16), [])
                XCTAssertEqual(input.hold(at: first), [])
                XCTAssertEqual(input.hold(at: 0.3), [.key(cw, down: false)])
                XCTAssertEqual(input.move(pair(0.24), time: 0.4), [])
                XCTAssertEqual(input.move(pair(-0.10), time: 0.5), [.key(ccw, down: true)])
                XCTAssertEqual(input.move(pair(0.07), time: 0.6), [.key(ccw, down: false), .key(cw, down: true)])
                XCTAssertEqual(input.end(order[0], time: 0.65), [.key(cw, down: false)])
                XCTAssertEqual(input.end(order[1], time: 0.7), [])
                XCTAssertNil(input.deadline)
            }
        }
    }

    func testOneSidedPanDoesNotRotateAndAThirdTouchStopsRotation() {
        var input = Input(.preset(.crpg))
        for rotate in [true, false] {
            _ = input.begin(1, at: item, time: 0)
            _ = input.begin(2, at: CGPoint(x: 330, y: 180), time: 0.01)
            XCTAssertEqual(input.move([1: CGPoint(x: 200, y: 156)]), [])
            let key: Int32 = rotate ? 69 : 83
            XCTAssertEqual(input.move([2: CGPoint(x: 330, y: rotate ? 204 : 156)]), [.key(key, down: true)])
            XCTAssertEqual(input.begin(3, at: item, time: 0.35), [.key(key, down: false)])
            for id in [3, 1, 2] { XCTAssertEqual(input.end(id, time: 0.4), []) }
        }
    }

    func testAddingFingerWhileAimingStartsCameraFromCurrentPointWithoutClicking() {
        let hover = CGPoint(x: 170, y: 180)
        let other = CGPoint(x: 300, y: 180)
        for pan in [false, true] {
            var input = Input(.preset(.crpg))
            _ = input.begin(1, at: item, time: 0)
            XCTAssertEqual(input.move([1: hover], time: 0.08), [.point(hover)])
            XCTAssertEqual(input.begin(2, at: other, time: 0.16), [])
            XCTAssertEqual(input.move([2: CGPoint(x: 301, y: 180)], time: 0.17), [])
            if pan {
                XCTAssertEqual(input.move([1: CGPoint(x: 153, y: 180), 2: CGPoint(x: 283, y: 180)],
                                          time: 0.2), [.key(68, down: true)])
            }
            XCTAssertEqual(input.end(1, time: 0.21), pan ? [.key(68, down: false)] : [])
            XCTAssertEqual(input.end(2, time: 0.23), [])
            XCTAssertNil(input.deadline)
        }
    }

    func testCameraCanTakeOverAStationaryTooltipButNotAnItemBeingCarried() {
        for carrying in [false, true] {
            var input = Input(.preset(.crpg))
            _ = input.begin(1, at: item, time: 0)
            XCTAssertEqual(input.hold(at: 0.43), [.point(item)])
            if carrying {
                XCTAssertEqual(input.move([1: slot], time: 0.5), [.button(0, down: true, at: item)])
            }
            XCTAssertEqual(input.begin(2, at: CGPoint(x: 330, y: 180), time: 0.53),
                           carrying ? [.button(0, down: false, at: item)] : [])
            XCTAssertEqual(input.move([1: CGPoint(x: 182, y: 180), 2: CGPoint(x: 312, y: 180)], time: 0.6),
                           carrying ? [] : [.key(68, down: true)])
            XCTAssertEqual(input.end(2, time: 0.62), carrying ? [] : [.key(68, down: false)])
            XCTAssertEqual(input.end(1, time: 0.64), [])
            XCTAssertNil(input.deadline)
        }
    }

    func testReplantEitherFingerBetweenCameraGesturesWithoutACommand() {
        let other = CGPoint(x: 330, y: 180)
        for remaining in [1, 2] {
            var input = Input(.preset(.crpg))
            _ = input.begin(1, at: item, time: 0)
            _ = input.begin(2, at: other, time: 0.16)
            // An intermittent contact must neither send Cancel nor block the next pan.
            XCTAssertEqual(input.end(2, time: 0.16), [])
            XCTAssertEqual(input.begin(2, at: other, time: 0.22), [])
            XCTAssertEqual(input.move([1: CGPoint(x: 177, y: 180), 2: CGPoint(x: 307, y: 180)], time: 0.3),
                           [.key(68, down: true)])
            XCTAssertEqual(input.end(3 - remaining, time: 0.32), [.key(68, down: false)])
            XCTAssertEqual(input.move([remaining: item], time: 0.5), [])
            XCTAssertNil(input.deadline)
            XCTAssertEqual(input.begin(3, at: other, time: 0.9), [])
            XCTAssertEqual(input.move([remaining: CGPoint(x: 200, y: 162), 3: CGPoint(x: 330, y: 198)], time: 1),
                           [.key(69, down: true)])
            XCTAssertEqual(input.end(3, time: 1.04), [.key(69, down: false)])
            _ = input.begin(4, at: other, time: 1.2)
            XCTAssertEqual(input.end(remaining, time: 1.25), [])
            XCTAssertEqual(input.end(4, time: 1.32), [])
            XCTAssertFalse(input.active)
            _ = input.begin(5, at: item, time: 2)
            _ = input.begin(6, at: other, time: 2.04)
            XCTAssertEqual(input.end(6, time: 2.12), [
                .button(1, down: true, at: item), .button(1, down: false, at: item)])
            XCTAssertEqual(input.end(5, time: 2.17), [])
        }
    }

    func testShortPanHasLimitedTravelAndLongPanReversesInPlace() throws {
        var input = Input(.preset(.crpg))
        _ = input.begin(1, at: item, time: 0)
        _ = input.begin(2, at: CGPoint(x: 300, y: 180), time: 0)
        func slide(_ x: CGFloat, _ time: TimeInterval) -> [DeckPointerEvent] {
            input.move([1: CGPoint(x: x, y: 180), 2: CGPoint(x: x + 100, y: 180)], time: time)
        }
        XCTAssertEqual(slide(215, 0.05), [.key(65, down: true)])
        let first = try XCTUnwrap(input.deadline)
        XCTAssertLessThan(first, 0.1)
        XCTAssertEqual(slide(225, 0.07), [])
        XCTAssertEqual(input.deadline, first)
        XCTAssertEqual(slide(250, 0.08), [])
        XCTAssertGreaterThan(try XCTUnwrap(input.deadline), first)
        XCTAssertEqual(slide(385, 0.1), [])
        XCTAssertEqual(slide(346, 0.13), [.key(65, down: false), .key(68, down: true)])
        XCTAssertEqual(input.hold(at: 0.19), [.key(68, down: false)])
        XCTAssertEqual(input.cancel(), [])
    }

    func testMapStopsWithoutLiftingAndResumesFromRest() throws {
        for action in [DeckPointerAction.wasd, .arrows] {
            var map = DeckPointerMap.preset(.crpg)
            map[.twoDrag] = action
            let left: Int32 = action == .wasd ? 65 : 37
            let right: Int32 = action == .wasd ? 68 : 39
            var input = Input(map)
            func drag(_ x: CGFloat, _ time: TimeInterval) -> [DeckPointerEvent] {
                input.move([1: CGPoint(x: x, y: 180), 2: CGPoint(x: x + 130, y: 180)], time: time)
            }
            _ = input.begin(1, at: item, time: 0)
            _ = input.begin(2, at: CGPoint(x: 330, y: 180), time: 0.01)
            XCTAssertEqual(drag(228, 0.1), [.key(left, down: true)])
            XCTAssertEqual(drag(291, 0.16), [])
            let due = try XCTUnwrap(input.deadline)
            XCTAssertEqual(input.hold(at: 0.19), [])
            XCTAssertEqual(drag(292, 0.2), [])
            XCTAssertEqual(input.deadline, due)
            XCTAssertEqual(input.hold(at: due), [.key(left, down: false)])
            XCTAssertNil(input.deadline)
            XCTAssertEqual(drag(290, 0.3), [])
            XCTAssertEqual(drag(265, 0.4), [.key(right, down: true)])
            XCTAssertEqual(input.end(2, time: 0.41), [.key(right, down: false)])
            XCTAssertEqual(input.end(1, time: 0.42), [])
            XCTAssertNil(input.deadline)

            map.stopPanAtRest = nil
            input = Input(map)
            _ = input.begin(1, at: item, time: 0)
            _ = input.begin(2, at: CGPoint(x: 330, y: 180), time: 0.01)
            XCTAssertEqual(drag(228, 0.1), [.key(left, down: true)])
            XCTAssertNil(input.deadline)
            XCTAssertEqual(input.hold(at: 3), [])
            XCTAssertEqual(input.cancel(), [.key(left, down: false)])
        }
    }

    func testLegacyEditsAndCopiesRetainTheirOwnButtons() throws {
        let old = Data(#"{"style":"crpg","maps":{"crpg":{"bindings":{"tap":"left","hold":"right","drag":"hover","twoDrag":"wasd"},"shortcuts":{},"holdMS":500,"threshold":14,"wheelStep":22,"pinch":true,"reverse":false,"reversePan":true}}}"#.utf8)
        var profile = DeckPointerProfile.load(old)
        XCTAssertEqual(profile.map[.hold], .right)
        XCTAssertNil(profile.map.twist)
        XCTAssertNil(profile.map.stopPanAtRest)
        XCTAssertNil(profile.map.sidebar)
        XCTAssertEqual(profile.map.threshold, 14)
        profile.reset()
        XCTAssertEqual(profile.map[.hold], .contextDrag)
        XCTAssertEqual(profile.map.twist, .qe)
        XCTAssertEqual(profile.map.sidebar, .right)
        profile.copyToCustom()
        profile.map.sidebar = .left
        profile.map.sidebarPosition = 850
        profile.map.twist = .eq
        let copy = DeckPointerProfile.load(try JSONEncoder().encode(profile))
        XCTAssertEqual(copy, profile)
        XCTAssertEqual(copy.map(for: .crpg), .preset(.crpg))
        for style in DeckPointerStyle.allCases where style != .crpg && style != .custom {
            XCTAssertNil(copy.map(for: style).sidebar)
            XCTAssertNil(copy.map(for: style).twist)
        }
    }

    func testCompactStripLeavesThirdInventoryAndFastTravelReachable() throws {
        let safe = CGRect(x: 0, y: 24, width: 1210, height: 790)
        for side in [DeckPointerMap.Sidebar.left, .right] {
            let expanded = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .expanded))
            let compact = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .basic))
            let outerSlot = CGPoint(x: side == .right ? 1016 : 194, y: 493)
            let travelList = CGPoint(x: side == .right ? 1035 : 175, y: 437)
            XCTAssertTrue(expanded.hitRegions.contains { $0.contains(outerSlot) })
            XCTAssertFalse(compact.hitRegions.contains { $0.contains(outerSlot) || $0.contains(travelList) })
            XCTAssertEqual(compact.columns, [[.highlight, .confirm, .cancel, .more]])
        }
    }

    func testExpandedTabletKeysLeaveTurnCountdownAndCombatLogClear() throws {
        // Portrait order, countdown under the minimap, and brief combat log
        // measured on an 11-inch iPad Pro during the timed helm encounter.
        let safe = CGRect(x: 0, y: 0, width: 1210, height: 807)
        let countdown = CGRect(x: 981, y: 316, width: 140, height: 108)
        let log = CGRect(x: 900, y: 570, width: 300, height: 68)
        let keys = try XCTUnwrap(DeckCRPGLayout(in: safe, side: .right, page: .expanded))
        XCTAssertEqual(keys.columns.count, 5)
        XCTAssertLessThanOrEqual(keys.frame.width, safe.width / 3)
        XCTAssertTrue(keys.frame.intersects(countdown))
        XCTAssertFalse(keys.hitRegions.contains { $0.intersects(countdown) || $0.intersects(log) })
        for side in [DeckPointerMap.Sidebar.left, .right] {
            let layout = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .expanded))
            let basic = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .basic))
            for (i, column) in layout.columns.enumerated() {
                for j in 0..<4 {
                    let x = layout.frame.minX + CGFloat(i) * (layout.key.width + layout.gap)
                    let y = layout.frame.maxY - layout.key.height - CGFloat(j) * (layout.key.height + layout.gap)
                    let box = CGRect(origin: CGPoint(x: x, y: y), size: layout.key)
                    XCTAssertEqual(layout.hitRegions.contains { $0.contains(box) }, j < column.count)
                    XCTAssertEqual(basic.frame.contains(box), column.count == 4)
                }
            }
        }
    }

    func testButtonsFitSafeAreasAndCoverOnlyTheirOwnStrip() throws {
        for size in [(375, 619), (667, 355), (760, 284), (1194, 810), (1366, 984), (320, 220)] {
            let safe = CGRect(x: 38, y: 14, width: size.0, height: size.1)
            for side in [DeckPointerMap.Sidebar.left, .right] {
                let small = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .basic))
                let large = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .expanded))
                let folded = try XCTUnwrap(DeckCRPGLayout(in: safe, side: side, page: .folded))
                XCTAssertEqual(Set(large.columns.flatMap { $0 }).count, 12)
                XCTAssertEqual(side == .right ? large.columns.last : large.columns.first, small.columns.first)
                if size.0 < 980 || size.0 < size.1 {
                    XCTAssertEqual(large.columns.count, 3)
                    XCTAssertEqual(large.hitRegions, [large.frame])
                }
                XCTAssertTrue(large.frame.contains(small.frame))
                XCTAssertTrue(small.frame.contains(folded.frame))
                XCTAssertEqual(small.frame.maxY, folded.frame.maxY)
                XCTAssertFalse(small.frame.contains(CGPoint(x: safe.midX, y: safe.midY)))
                for layout in [small, large, folded] {
                    XCTAssertTrue(safe.contains(layout.frame))
                    XCTAssertGreaterThanOrEqual(layout.key.width, 44)
                    XCTAssertGreaterThanOrEqual(layout.key.height, 44)
                }
            }
        }
        XCTAssertNil(DeckCRPGLayout(in: .zero, side: .right, page: .expanded))
    }

    func testFloatingBarClearsInitiativeWithoutMovingSavedAnchor() {
        let anchor = CGPoint(x: 0.495, y: 0.067)
        for size in [CGSize(width: 1210, height: 834), CGSize(width: 667, height: 375),
                     CGSize(width: 390, height: 840)] {
            let turnOrder = DeckCRPGLayout.turnOrder(in: size)
            let safe = CGRect(origin: .zero, size: size).insetBy(dx: 12, dy: 18)
            for folded in [true, false] {
                func frame(_ zone: CGRect?, _ shift: CGSize = .zero) -> CGRect {
                    DeckPlayLayout(viewport: size, safe: safe, anchor: anchor, shift: shift,
                                   collapsed: folded, layouts: true, help: true, quickSwitch: true,
                                   escape: true, turnOrder: zone).frame
                }
                XCTAssertTrue(frame(nil).intersects(turnOrder))
                XCTAssertFalse(frame(turnOrder).intersects(turnOrder))
                XCTAssertTrue(safe.contains(frame(turnOrder)))
                if size.width > 1000 { XCTAssertLessThan(frame(turnOrder).maxX, turnOrder.minX) }
                let drag = CGSize(width: 15, height: 10)
                XCTAssertEqual(frame(turnOrder, drag), frame(nil, drag))
            }
        }
    }

    func testMoveStripAsAUnitAndReopenInsideResizedSafeArea() throws {
        let safe = CGRect(x: 25, y: 18, width: 1150, height: 777)
        for page in [DeckCRPGLayout.Page.basic, .expanded, .folded] {
            for dy in [-1000, -180, 48, 1000] {
                let drag = CGSize(width: -1300, height: dy)
                let moved = try XCTUnwrap(DeckCRPGLayout(in: safe, side: .right, page: page, drag: drag))
                XCTAssertTrue(safe.contains(moved.frame))
                XCTAssertEqual(moved.dock, .left)
                let position = try XCTUnwrap(moved.position)
                let reopened = try XCTUnwrap(DeckCRPGLayout(in: safe, side: .left, page: .expanded, position: position))
                XCTAssertEqual(moved.frame.maxY, reopened.frame.maxY, accuracy: 1)
                let phone = CGRect(x: 47, y: 0, width: 631, height: 301)
                let rotated = try XCTUnwrap(DeckCRPGLayout(in: phone, side: .left, page: .expanded, position: position))
                XCTAssertTrue(phone.contains(rotated.frame))
            }
        }
    }
}
