// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class ReleaseTests: XCTestCase {
    func testProductTagIgnoresEngineAndBuildNumbers() {
        for raw in ["0.4.0", "4.7.11-rc.2"] {
            let release = DeckRelease(info: ["GLaDiOSReleaseVersion": raw,
                                             "CFBundleVersion": "1023", "IDeckBuild": "local"])
            XCTAssertEqual(release.tag, "v" + raw)
            XCTAssertEqual(release.title, "GLaDiOS v" + raw)
            XCTAssertEqual(release.about, (DeckLanguage.isChinese ? "版本 v" : "Version v") + raw)
        }
    }

    func testMissingOrInvalidMarkerNeverDisplaysTemplateVersion() {
        for info: [String: Any]? in [nil, ["CFBundleShortVersionString": "0.1.1023", "CFBundleVersion": "1023"],
                                    ["GLaDiOSReleaseVersion": 1023], ["GLaDiOSReleaseVersion": "1023"],
                                    ["GLaDiOSReleaseVersion": ""], ["GLaDiOSReleaseVersion": "v1.2.3"]] {
            let release = DeckRelease(info: info)
            XCTAssertNil(release.tag)
            XCTAssertEqual(release.about, DeckLanguage.isChinese ? "版本未知" : "Version unknown")
            XCTAssertEqual(release.title, "GLaDiOS · " + release.about)
        }
    }
}
