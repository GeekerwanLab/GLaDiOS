// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class ToolSummaryTests: XCTestCase {
    private let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func setUpWithError() throws {
        let game = drive.appendingPathComponent("Game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        // Only a synthetic PE header. No program is executed.
        var bytes = Data(repeating: 0, count: 512)
        bytes[0] = 77; bytes[1] = 90; bytes[60] = 80
        bytes[80] = 80; bytes[81] = 69; bytes[84] = 0x64; bytes[85] = 0x86
        bytes[86] = 1; bytes[100] = 0xf0; bytes[102] = 2; bytes[104] = 0x0b; bytes[105] = 2
        try bytes.write(to: game.appendingPathComponent("sample.exe"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: drive)
    }

    private func makeStage(_ state: DeckToolResult.State?, code: UInt32) throws -> DeckToolStage {
        let root = try DeckFileRoot(base: drive, relative: DeckFilePath("Game"), windows: "C:\\Game")
        let path = try DeckFilePath("sample.exe")
        let item = DeckFileItem(path: path, stamp: try XCTUnwrap(root.stamp(path)))
        let run = try DeckToolRun(gameID: "sample", root: root, program: item)
        let stage = try DeckToolStage(request: run, drive: drive, binary: root.localURL(path))
        if let state {
            var data = Data("IDT1".utf8)
            for value in [state.rawValue, code] {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            let status = drive.appendingPathComponent(stage.directory).appendingPathComponent("status")
            try data.write(to: status, options: .atomic)
        }
        return stage
    }

    func testSessionEndingDuringChildWaitKeepsMainExitCodeWithoutFinishingStage() throws {
        let cases: [(UInt32, String)] = [(0, "0"), (1602, "1602"), (3010, "3010"), (0xc0000135, "0xC0000135")]
        let fallback = try makeStage(nil, code: 0).summary(quit: true)
        let requested = try XCTUnwrap(fallback.split(separator: "\n").first)
        for (code, number) in cases {
            let stage = try makeStage(.children, code: code)
            let summary = stage.summary(quit: false)
            XCTAssertEqual(summary, try makeStage(.untracked, code: code).summary(quit: false))
            XCTAssertTrue(summary.contains(number))
            XCTAssertEqual(stage.summary(quit: true), String(requested) + "\n" + summary)

            let status = try XCTUnwrap(stage.last)
            XCTAssertEqual(status.state, .children)
            XCTAssertTrue(status.message.contains(number))
            XCTAssertFalse(summary.hasPrefix(status.message))
            XCTAssertFalse(status.finished)
            let start = Date(timeIntervalSince1970: 100)
            XCTAssertFalse(stage.shouldReturn(userProcesses: 0, now: start))
            XCTAssertFalse(stage.shouldReturn(userProcesses: 0, now: start + 10))
        }
    }

    func testMissingAndRunningStatusKeepFallbacks() throws {
        let missing = try makeStage(nil, code: 0)
        let running = try makeStage(.running, code: 3010)
        XCTAssertNotEqual(missing.summary(quit: true), missing.summary(quit: false))
        for quit in [true, false] {
            XCTAssertEqual(running.summary(quit: quit), missing.summary(quit: quit))
        }
    }

    func testFinishedStatusKeepsItsMessageEvenWhenQuitWasRequested() throws {
        for state: DeckToolResult.State in [.exited, .failed, .untracked] {
            let stage = try makeStage(state, code: 3010)
            let status = try XCTUnwrap(stage.result())
            XCTAssertTrue(status.finished)
            let summary = stage.summary(quit: false)
            XCTAssertTrue(summary.hasPrefix(status.message))
            XCTAssertEqual(stage.summary(quit: true), summary)
        }
    }
}
