// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class InstallSpaceTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    private func local(_ size: Int64?, _ free: Int64?) -> DeckInstallSpace {
        DeckInstallSpace(estimate: size, external: false, drive: "USB", deviceFree: free, externalFree: 99 * gb)
    }

    func testCompareBytesBeforeRounding() {
        let low = local(17 * gb, 9 * gb)
        XCTAssertEqual(low.available, 9 * gb)
        XCTAssertFalse(low.line.contains("USB"))
        XCTAssertTrue(low.line.contains(DeckLanguage.isChinese ? "预计占用" : "Estimated install size"))
        XCTAssertTrue(low.warning?.contains(DeckInstallSpace.bytes(8 * gb)) == true)
        let near = local(17 * gb, 17 * gb - 1)
        XCTAssertTrue(near.warning?.contains(DeckLanguage.isChinese ? "空间可能不足" : "Space may be tight") == true)
        XCTAssertNil(local(17 * gb, 17 * gb).warning)
        XCTAssertNil(local(17 * gb, 17 * gb + 1).warning)
    }

    func testSizeAndUnitStayTogether() {
        let sample = local(17 * gb + gb / 2, 14 * gb)
        XCTAssertTrue(sample.line.contains("17.5\u{00A0}GB"))
        XCTAssertTrue(sample.line.contains("14\u{00A0}GB"))
        XCTAssertTrue(sample.warning?.contains("3.5\u{00A0}GB") == true)
        XCTAssertTrue(sample.warning?.contains(DeckLanguage.isChinese ? "临时空间" : "temporary files") == true)
    }

    func testUnknownAndZero() {
        for input: Int64? in [nil, -1, .max] {
            let missing = local(input, input)
            XCTAssertNil(missing.warning)
            XCTAssertNil(missing.available)
            XCTAssertNil(missing.estimate)
            XCTAssertEqual(missing.line, DeckLanguage.isChinese ? "安装大小未知 · 本机可用空间未知" :
                            "Install size unknown · Free space on this device unknown")
        }
        XCTAssertNil(local(0, 0).estimate)
        for count: Int64 in 0...2 {
            let value = local(2, count)
            XCTAssertTrue(value.line.contains(DeckInstallSpace.bytes(count)))
            XCTAssertEqual(value.warning != nil, count < 2)
        }
    }

    func testOnlySelectedVolumeAndCurrentGame() {
        let name = "SSD 2"
        let low = DeckInstallSpace(estimate: 9 * gb, external: true, drive: name, deviceFree: 30 * gb, externalFree: 0)
        XCTAssertEqual(low.available, 0)
        XCTAssertTrue(low.line.contains(name))
        XCTAssertNotNil(low.warning)
        for drive in [nil, "", name] {
            let next = DeckInstallSpace(estimate: 17 * gb, external: true, drive: drive, deviceFree: 0,
                                        externalFree: drive == name ? nil : gb)
            XCTAssertNil(next.available)
            XCTAssertNil(next.warning)
            XCTAssertFalse(next.line.contains(DeckInstallSpace.bytes(9 * gb)))
        }
        XCTAssertNil(local(nil, 0).warning)
        XCTAssertNil(local(gb, nil).warning)
    }
}
