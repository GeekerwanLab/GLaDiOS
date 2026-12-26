// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class ProductTextTests: XCTestCase {
    func testGuidanceFromPreviousBuildOrUpstream() {
        let raw = "BCD Dock is starting. 请重启iDeck。\n# Restart BCD."
        let display = "GLaDiOS Dock is starting. 请重启GLaDiOS。\n# Restart GLaDiOS."
        XCTAssertEqual(DeckProductText.guidance(raw), display)
        XCTAssertEqual(DeckProductText.guidance(display), display)
        XCTAssertEqual(DeckProductText.guidance("Reporter (BCD pull request #73)"),
                       "Reporter (upstream pull request #73)")
    }

    func testTechnicalNamesAreNotTreatedAsAppTitles() {
        for text in [#"C:\ProgramData\BCD\Epic"#, "app/Bcd/Input", "https://example.org/BCD/readme",
                     "env.BCD_USER", "JIT.iDeck.v1", "BCD.config", "iDeck-Loopback.conf",
                     "BCD_LOCAL", "LICENSE-BCD.md", "iDeckPlatform", "BCDGPU"] {
            XCTAssertEqual(DeckProductText.guidance(text), text)
        }
    }
}
