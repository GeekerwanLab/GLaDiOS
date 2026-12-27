// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class FXLineEditingTests: XCTestCase {
    typealias FX = BCDLocalFX
    private let screen = FX.Size(2316,1512)

    func testMixedEndingsKeepUneditedBytesAndReplaceAllDuplicates() throws {
        let head = "# cafe\u{301} \t\n\r\nenv.TEST=a=b\n"
        let tail = "  bcd-fx-input = 960x626 \n# 末行"
        let text = head + "bcd-fx-mode=off\r\n\n bcd-fx-mode = speed \n" + tail
        let expected = [FX.key:"speed", FX.input:"960x626"]
        XCTAssertEqual(DeckFXFile.values(text),expected)
        let draft = DeckFXDraft([FX.key:"quality", FX.source:"xess"])
        let result = try DeckFXFile.merged(text,expected:expected,draft:draft,resolution:"968x632",screen:screen)
        let wanted = head + "\n" + tail + "\r\nbcd-fx-mode = quality\r\nbcd-fx-source = xess\r\n"
        XCTAssertEqual(Array(result.utf8),Array(wanted.utf8))
    }

    func testBlankLinesBeforeUnterminatedSettingSurvive() throws {
        let text = "\n\nbcd-fx-source=xess\r\n\nbcd-fx-mode=speed"
        let expected = [FX.source:"xess", FX.key:"speed"]
        let draft = DeckFXDraft([FX.key:"auto"])
        let result = try DeckFXFile.merged(text,expected:expected,draft:draft,resolution:"968x632",screen:screen)
        XCTAssertEqual(result,"\n\n\nbcd-fx-mode = auto\r\n")
    }

    func testFinalCarriageReturnRemainsDataInBothEditors() throws {
        for suffix in ["\r", " \r", "\r\r", "\r \r"] {
            let text = "# A\nbcd-fx-source=xess" + suffix
            let expected = [FX.source: "xess" + suffix]
            let off = try DeckFXFile.merged(text, expected:expected, draft:DeckFXDraft(),
                                           resolution:"968x632", screen:screen)
            let metal = DeckFrameMode.metal.updating(text)
            XCTAssertEqual(DeckFrameMode.metal.updating(metal), metal)
            for result in [off, metal] {
                XCTAssertTrue(result.utf8.starts(with: (text + "\r\n").utf8))
                XCTAssertEqual(DeckFXFile.values(result)[FX.source], expected[FX.source])
            }
        }
    }

    func testFrameEditPreservesUnrelatedMixedEndings() {
        let kept = "# A\nbcd-fx-source=xess\r\n\n# B\n"
        let source = "vt-interpolation = 1\n" + kept + "lossless-scaling = 0\r\n"
        let edited = DeckFrameMode.metal.updating(source)
        XCTAssertEqual(Data(edited.utf8), Data((kept + "env.MADEIRA_FRAMEGEN = 1\r\n").utf8))
        XCTAssertEqual(DeckFrameMode.metal.updating(edited), edited)
    }

    func testBareCarriageReturnStaysInsideLine() throws {
        let text = "# comment\rbcd-fx-mode=speed\nbcd-fx-source=ngx\rbcd-fx-input=123"
        let expected = [FX.source:"ngx\rbcd-fx-input=123"]
        XCTAssertEqual(DeckFXFile.values(text),expected)
        let result = try DeckFXFile.merged(text,expected:expected,draft:DeckFXDraft(),resolution:"",screen:screen)
        XCTAssertEqual(result,text + "\nbcd-fx-mode = off\n")
    }

    func testConflictPrecedesInvalidDraft() {
        let invalid = DeckFXDraft([FX.key:"invalid"])
        XCTAssertThrowsError(try DeckFXFile.merged("bcd-fx-mode=off",expected:[:],draft:invalid,
                                                  resolution:"",screen:screen)) {
            XCTAssertEqual($0 as? DeckFXWriteError,.changed)
        }
    }
}
