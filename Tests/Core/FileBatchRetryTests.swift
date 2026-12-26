// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class FileBatchRetryTests: XCTestCase {
    private func withBatch(_ body: (DeckFileBatch, URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let game = base.appendingPathComponent("game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = try DeckFileRoot(base: base, relative: .init("game"), windows: "C:\\game")
        try body(DeckFileBatch(root, title: "Retry"), game)
    }

    private func stage(_ batch: DeckFileBatch, _ name: String, _ text: String) throws {
        let data = Data(text.utf8)
        try batch.file(.init(name), size: Int64(data.count)) { try $0.write(contentsOf: data) }
    }

    func testSamePathCanFailRepeatedlyThenRetryWithDifferentCase() throws {
        try withBatch { batch, game in
            try stage(batch, "keep.txt", "ok")
            let path = try DeckFilePath("额外/sub/Bad.txt")
            XCTAssertThrowsError(try batch.file(path, size: 3) { try $0.write(contentsOf: Data([1])) }) {
                XCTAssertEqual($0 as? DeckFileError, .changed)
            }
            XCTAssertThrowsError(try batch.file(path, size: .max) { _ in XCTFail() }) {
                XCTAssertEqual($0 as? DeckFileError, .space)
            }
            XCTAssertThrowsError(try batch.file(path, size: nil) { handle in
                try handle.write(contentsOf: Data([2]))
                throw DeckFileError.space
            }) { XCTAssertEqual($0 as? DeckFileError, .space) }
            XCTAssertThrowsError(try batch.file(path, size: nil) { _ in throw CancellationError() }) {
                XCTAssertTrue($0 is CancellationError)
            }

            try stage(batch, "额外/SUB/bad.TXT", "new")
            let plan = try batch.finish()
            XCTAssertEqual(plan.record.changes.map(\.path), ["keep.txt", "额外", "额外/SUB", "额外/SUB/bad.TXT"])
            try plan.commit(overwrite: false)
            XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("keep.txt")), Data("ok".utf8))
            XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("额外/SUB/bad.TXT")), Data("new".utf8))
        }
    }

    func testSkippingFailedFileLeavesOnlyEarlierSlotsAndChanges() throws {
        try withBatch { batch, game in
            try stage(batch, "keep.txt", "ok")
            XCTAssertThrowsError(try batch.file(.init("tmp/sub/short"), size: 1) { _ in }) {
                XCTAssertEqual($0 as? DeckFileError, .changed)
            }
            let plan = try batch.finish()
            XCTAssertEqual(plan.record.changes.map(\.path), ["keep.txt"])
            XCTAssertEqual(try plan.withSlots(DeckFileRoot.names), ["0.in"])
            try plan.commit(overwrite: false)
            XCTAssertFalse(FileManager.default.fileExists(atPath: game.appendingPathComponent("tmp").path))
            XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("keep.txt")), Data("ok".utf8))
        }
    }

    func testExistingParentsAndDuplicateChecksSurviveFailure() throws {
        try withBatch { batch, game in
            let assets = game.appendingPathComponent("Assets")
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: false)
            try stage(batch, "assets/Mods/keep.txt", "ok")
            try batch.directory(.init("ASSETS/mods/Empty"), requireNew: true)
            XCTAssertThrowsError(try batch.file(.init("assets/MODS/empty/tmp/bad"), size: 1) { _ in }) {
                XCTAssertEqual($0 as? DeckFileError, .changed)
            }
            for name in ["Assets/Mods/KEEP.txt", "assets/mods/keep.txt", "assets/mods/EMPTY"] {
                XCTAssertThrowsError(try stage(batch, name, "duplicate")) {
                    XCTAssertEqual($0 as? DeckFileError, .duplicate)
                }
            }
            try stage(batch, "assets/mods/empty/Tmp", "next")
            let plan = try batch.finish()
            XCTAssertEqual(plan.record.changes.map(\.path), [
                "Assets/Mods", "Assets/Mods/keep.txt", "Assets/Mods/Empty", "Assets/Mods/Empty/Tmp"
            ])
            try plan.commit(overwrite: false)
            XCTAssertEqual(try batch.root.stamp(.init("Assets/Mods/Empty"))?.directory, true)
            XCTAssertEqual(try Data(contentsOf: assets.appendingPathComponent("Mods/keep.txt")), Data("ok".utf8))
        }
    }
}
