// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class FXProfileFileTests: XCTestCase {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let limit = 4 * 1024 * 1024
    private let offLine = Data("bcd-fx-mode = off\n".utf8)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func comment(bytes: Int, prefix: String = "#") -> Data {
        let padding = String(repeating: "a", count: bytes - prefix.utf8.count - 1)
        return Data((prefix + padding + "\n").utf8)
    }

    private func writeOff() throws -> [String: String] {
        try DeckFXFile.write(url, expected: [:], draft: DeckFXDraft(),
                             resolution: "968x632", screen: .init(2316, 1512))
    }

    func testReadAtLimitAndOneByteOver() throws {
        let full = comment(bytes: limit, prefix: "#注")
        try full.write(to: url)
        XCTAssertEqual(Data(try DeckFXFile.load(url).utf8), full)
        try (full + Data([0x0a])).write(to: url)
        XCTAssertThrowsError(try DeckFXFile.load(url)) {
            XCTAssertEqual($0 as? DeckFXWriteError, .malformed)
        }
    }

    func testWriteExactlyAtLimitCanBeReadBack() throws {
        let original = comment(bytes: limit - offLine.count, prefix: "#注")
        try original.write(to: url)
        let saved = try writeOff()
        let loaded = try DeckFXFile.load(url)
        XCTAssertEqual(loaded.utf8.count, limit)
        XCTAssertEqual(Data(loaded.utf8), original + offLine)
        XCTAssertEqual(saved, [BCDLocalFX.key: "off"])
        XCTAssertEqual(DeckFXFile.values(loaded), saved)
    }

    func testOversizedWritePreservesOriginalBytes() throws {
        for original in [comment(bytes: limit), comment(bytes: limit - offLine.count + 1, prefix: "#注")] {
            try original.write(to: url)
            XCTAssertThrowsError(try writeOff()) {
                XCTAssertEqual($0 as? DeckFXWriteError, .malformed)
            }
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertEqual(Data(try DeckFXFile.load(url).utf8), original)
        }
    }

    func testFrameModeSharesProfileWriteLimit() throws {
        let line = Data("env.MADEIRA_FRAMEGEN = 1\n".utf8)
        let fits = comment(bytes: limit - line.count, prefix: "#注")
        try fits.write(to: url)
        try DeckFXFile.write(url, frameMode: .metal, global: [:])
        XCTAssertEqual(Data(try DeckFXFile.load(url).utf8), fits + line)

        for size in [limit - line.count + 1, limit] {
            let original = comment(bytes: size, prefix: "#注")
            try original.write(to: url)
            XCTAssertThrowsError(try DeckFXFile.write(url, frameMode: .metal, global: [:])) {
                XCTAssertEqual($0 as? DeckFXWriteError, .malformed)
            }
            XCTAssertEqual(try Data(contentsOf: url), original)
            XCTAssertEqual(Data(try DeckFXFile.load(url).utf8), original)
        }
    }

    func testMissingEmptyMalformedAndDirectory() throws {
        XCTAssertEqual(try DeckFXFile.load(url), "")
        try Data().write(to: url)
        XCTAssertEqual(try DeckFXFile.load(url), "")
        for invalid in [Data([0xff]), Data([0x23, 0, 0x0a])] {
            try invalid.write(to: url)
            XCTAssertThrowsError(try DeckFXFile.load(url)) {
                XCTAssertEqual($0 as? DeckFXWriteError, .malformed)
            }
        }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try DeckFXFile.load(url)) {
            XCTAssertEqual($0 as? DeckFXWriteError, .unavailable)
        }
    }
}
