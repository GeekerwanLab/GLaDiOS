// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class ConfigReviewTests: XCTestCase {
    func testDraftLineNumbersAndLastAssignments() throws {
        let draft = "\u{FEFF} a = 1\r\n\r\n# a=2\r\nb=3\n b =\na=4\na=5\nA=6"
        let report = DeckConfigReview(draft)
        XCTAssertEqual(report.keyCount, 3)
        XCTAssertEqual(report.repeated, [.init(first: 1, last: 7), .init(first: 4, last: 5)])
        XCTAssertTrue(report.hasNext)
        let second = try XCTUnwrap(report.next())
        XCTAssertEqual(second.index, 1)
        XCTAssertNil(second.next())
        XCTAssertTrue(second.summary(in: .english).contains("line 5"))
        XCTAssertTrue(second.summary(in: .chinese).contains("第 5 行"))
        XCTAssertEqual(report.index, 0)
    }

    func testNoKeysOneKeyAndNoRepeatedKeys() {
        for (count, text) in ["\n # example=0\n =1\nimproper", "key=", "key=one=two\nKey=3"].enumerated() {
            let report = DeckConfigReview(text)
            XCTAssertEqual(report.keyCount, count)
            XCTAssertTrue(report.repeated.isEmpty)
            XCTAssertNil(report.next())
            XCTAssertNotEqual(report.summary(in: .english), report.summary(in: .chinese))
        }
    }

    func testReportDoesNotCarryKeysOrValues() {
        let report = DeckConfigReview("env.privateName = privateValue\n env.privateName=privateValue")
        XCTAssertEqual(report.repeated, [.init(first: 1, last: 2)])
        for language in DeckLanguage.allCases {
            XCTAssertFalse(report.summary(in: language).contains("private"))
        }
        XCTAssertFalse(String(reflecting: report).contains("private"))
    }
}
