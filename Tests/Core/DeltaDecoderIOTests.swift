// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

extension GameDeltaTests {
    private func applicationHeader(_ count: Int, suffix: String = "") -> Data {
        let application = Data(repeating: 65, count: count - suffix.utf8.count) + Data(suffix.utf8)
        return Data([0xd6,0xc3,0xc4,0,4]) + encode(count) + application
    }

    private func checkDelta(_ bytes: Data, windows: Int, expected: String) throws {
        let patch = try write("input.vcdiff", bytes)
        let inspection = try DeckDeltaDecoder(patch, in: root).inspect()
        XCTAssertEqual(inspection.windows, windows)
        XCTAssertEqual(inspection.size, Int64(expected.utf8.count))
        XCTAssertNil(inspection.digest)

        let source = try root.read(write("source.dat", Data()))
        let out = home.appendingPathComponent("result")
        try Data().write(to: out)
        let output = try FileHandle(forUpdating: out)
        defer { try? source.close(); try? output.close() }
        let delta = try DeckDeltaDecoder(patch, in: root)
        var progress = [Int64]()
        let report = try delta.apply(source: source, output: output) { progress.append($0) }
        XCTAssertEqual(report.windows, inspection.windows)
        XCTAssertEqual(report.size, inspection.size)
        XCTAssertEqual(report.digest, digest(expected))
        XCTAssertEqual(progress.count, windows)
        XCTAssertEqual(progress.last, report.size)
        XCTAssertEqual(try Data(contentsOf: out), Data(expected.utf8))
        XCTAssertThrowsError(try delta.inspect())
    }

    func testDeltaSplitLengthLargeSectionAndPreviousWindow() throws {
        let text = String(repeating: "0123456789abcdef", count: 600)
        let size = encode(text.utf8.count)
        let instructions = Data([1]) + size
        var body = size + Data([0]) + size + Data([UInt8(instructions.count), 0])
        body += Data(text.utf8) + instructions
        let first = Data([0]) + encode(body.count) + body
        let previous = Data([2,4,0,7,4,0,0,1,1,20,0])
        let expected = text + "0123"
        // The first header puts the two-byte encoded length at 4095...4096.
        // The second fills the maximum application header across the buffer.
        for count in [4087, 64 << 10] {
            let header = applicationHeader(count, suffix: "/out#\(digest(expected))//source.dat")
            try checkDelta(header + first + previous, windows: 2, expected: expected)
        }
    }

    func testDeltaChecksumAndSectionsAcrossReadBoundary() throws {
        // ADD "AB", overlapping COPY 4, with Adler-32 for "ABABAB".
        let window = Data([4,14,6,0,2,2,1, 0x05,0x64,0x01,0x8a, 65,66,3,20,0])
        var windows = Data()
        for _ in 0..<255 { windows += window }
        // End at 4096, or split the final window in the instruction, data or checksum bytes.
        for extra in [0, 2, 4, 7] {
            let header = applicationHeader(10 + extra)
            XCTAssertEqual(header.count + windows.count, 4096 + extra)
            try checkDelta(header + windows, windows: 255, expected: String(repeating: "ABABAB", count: 255))
        }
    }

    func testDeltaTruncationAndStampChangeAfterReadAhead() throws {
        let header = applicationHeader(4087)
        let window = Data([0,7,1,0,1,1,0,65,2])
        for bytes in [header + Data([0,0x81]), header + window.dropLast(), header + window + Data([0]),
                      applicationHeader(4098).dropLast(), applicationHeader(65_537) + window] {
            let patch = try write("short.vcdiff", bytes)
            XCTAssertThrowsError(try DeckDeltaDecoder(patch, in: root).inspect())
        }

        // Lose the final instruction after opening, or keep all 4097 original
        // bytes valid and require the final stamp check to reject a growing file.
        for length: UInt64 in [4096, 4098] {
            let patch = try write("changed.vcdiff", applicationHeader(4081) + window)
            let delta = try DeckDeltaDecoder(patch, in: root)
            let file = try FileHandle(forWritingTo: game.appendingPathComponent("changed.vcdiff"))
            defer { try? file.close() }
            try file.truncate(atOffset: length)
            XCTAssertThrowsError(try delta.inspect())
        }
    }
}
