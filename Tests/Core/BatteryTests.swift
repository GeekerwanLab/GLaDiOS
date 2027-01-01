// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class BatteryTests: XCTestCase {
    func testPreservesEveryReportedPercentIncludingCoarseSamples() throws {
        for percent in 0...100 {
            let battery = try XCTUnwrap(DeckBattery(level: Float(percent) / 100, state: .unplugged))
            XCTAssertEqual(battery.percent, percent)
            XCTAssertEqual(battery.caption, "≈\(percent)%")
        }
        XCTAssertEqual(DeckBattery(level: 0.0999, state: .unknown)?.percent, 10)
        XCTAssertEqual(DeckBattery(level: 0.1601, state: .unknown)?.percent, 16)
    }

    func testInvalidLevelDoesNotClaimEmptyOrFull() {
        for level: Float in [-1, -0.01, 1.01, .infinity, -.infinity, .nan, .greatestFiniteMagnitude] {
            XCTAssertNil(DeckBattery(level: level, state: .unknown))
        }
    }

    func testChargingCanChangeWithoutALevelChange() throws {
        let charging = try XCTUnwrap(DeckBattery(level: 0.09, state: .charging))
        let unplugged = try XCTUnwrap(DeckBattery(level: 0.09, state: .unplugged))
        XCTAssertNotEqual(charging, unplugged)
        XCTAssertEqual(charging.caption, unplugged.caption)
        XCTAssertEqual(charging.accessibilityLabel(in: .chinese), "电量约 9%，正在充电")
        XCTAssertEqual(charging.accessibilityLabel(in: .english), "Battery about 9%, charging")
        XCTAssertEqual(unplugged.accessibilityLabel(in: .chinese), "电量约 9%")
        XCTAssertEqual(unplugged.accessibilityLabel(in: .english), "Battery about 9%")
    }

    func testRoundedValueDoesNotDeterminePowerState() throws {
        let charging = try XCTUnwrap(DeckBattery(level: 1, state: .charging))
        let full = try XCTUnwrap(DeckBattery(level: 1, state: .full))
        XCTAssertEqual(charging.caption, "≈100%")
        XCTAssertEqual(charging.accessibilityLabel(in: .english), "Battery about 100%, charging")
        XCTAssertEqual(full.caption, "100%")
        XCTAssertEqual(full.accessibilityLabel(in: .chinese), "电量 100%，已充满")
        XCTAssertEqual(full.accessibilityLabel(in: .english), "Battery 100%, fully charged")
        let limited = try XCTUnwrap(DeckBattery(level: 0.8, state: .full))
        XCTAssertEqual(limited.caption, "≈80%")
        XCTAssertEqual(limited.accessibilityLabel(in: .english), "Battery about 80%, plugged in")
        XCTAssertEqual(DeckBattery(level: 1, state: .unknown)?.accessibilityLabel(in: .english), "Battery about 100%")
    }
}
