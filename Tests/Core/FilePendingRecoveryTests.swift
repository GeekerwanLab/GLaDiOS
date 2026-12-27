// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class FilePendingRecoveryTests: XCTestCase {
    private let fm = FileManager.default
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var root: DeckFileRoot!

    override func setUpWithError() throws {
        try fm.createDirectory(at: base.appendingPathComponent("game"), withIntermediateDirectories: true)
        root = try DeckFileRoot(base: base, relative: DeckFilePath("game"), windows: "C:\\game")
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func url(_ path: String) -> URL { root.url.appendingPathComponent(path) }
    private func slots(_ plan: DeckFilePlan) -> String { DeckFilePath.vault + "/" + plan.id.uuidString }
    private func move(_ from: String, _ to: String) throws { try fm.moveItem(at: url(from), to: url(to)) }
    private func read(_ path: String) throws -> String { try String(contentsOf: url(path), encoding: .utf8) }

    private func write(_ path: String, _ value: String) throws {
        try fm.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url(path))
    }

    private func batch(_ paths: String...) throws -> DeckFileBatch {
        let batch = try DeckFileBatch(root, title: "Update")
        for path in paths {
            try batch.file(DeckFilePath(path), size: 5) { try $0.write(contentsOf: Data("after".utf8)) }
        }
        return batch
    }

    private func interruptUndo(_ batch: DeckFileBatch) throws -> DeckFilePlan {
        let plan = try batch.finish()
        try plan.commit(overwrite: true)
        try move(slots(plan) + "/done", slots(plan) + "/pending")
        return try XCTUnwrap(DeckFilePlan.latest(root))
    }

    func testNewSaveBlocksWholePendingBatchBeforeAnyRename() throws {
        try write("game.dat", "before")
        let plan = try interruptUndo(batch("mod/menu", "game.dat"))
        try write("mod/save.sav", "progress")

        XCTAssertThrowsError(try plan.undo()) { XCTAssertEqual($0 as? DeckFileError, .recovery) }
        XCTAssertEqual(try read("game.dat"), "after")
        XCTAssertEqual(try read("mod/menu"), "after")
        XCTAssertEqual(try read("mod/save.sav"), "progress")
        XCTAssertEqual(try read(slots(plan) + "/2.old"), "before")
        XCTAssertEqual(try DeckFilePlan.latest(root)?.interrupted, true)

        try move("mod/save.sav", "save.sav")
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try read("game.dat"), "before")
        XCTAssertEqual(try read("save.sav"), "progress")
        XCTAssertNil(try root.stamp(DeckFilePath("mod")))
    }

    func testPendingDirectoryMoveChecksContentsBeforeMovingBack() throws {
        try write("old/one", "source")
        let folder = try XCTUnwrap(root.list(.root).items.first)
        let update = try batch()
        try update.relocate(folder, to: DeckFilePath("next"))
        let plan = try interruptUndo(update)
        try write("next/new-save", "progress")

        XCTAssertThrowsError(try plan.undo()) { XCTAssertEqual($0 as? DeckFileError, .recovery) }
        XCTAssertNil(try root.stamp(folder.path))
        XCTAssertEqual(try read("next/new-save"), "progress")
        XCTAssertEqual(try read("next/one"), "source")

        try move("next/new-save", "save")
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try read("old/one"), "source")
        XCTAssertEqual(try read("save"), "progress")
    }

    @MainActor
    func testCancelledPendingUndoKeepsBackupAndDestination() async throws {
        try write("game.dat", "before")
        let plan = try interruptUndo(batch("game.dat"))
        let result = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return Result { try plan.undo() }
        }.value
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try read("game.dat"), "after")
        XCTAssertEqual(try read(slots(plan) + "/0.old"), "before")
        XCTAssertEqual(try DeckFilePlan.latest(root)?.interrupted, true)
    }

    func testMissingOriginalBlocksPendingFileRecoveryUntilItReturns() throws {
        for action in ["delete", "overwrite", "move"] {
            let target = action + ".dat"
            try write(target, "before")
            let update = try batch()
            switch action {
            case "delete":
                let file = try XCTUnwrap(root.list(.root).items.first { $0.name == target })
                try update.relocate(file, to: nil)
            case "move":
                try write("incoming", "after")
                let file = try XCTUnwrap(root.list(.root).items.first { $0.name == "incoming" })
                try update.relocate(file, to: DeckFilePath(target))
            default:
                try update.file(DeckFilePath(target), size: 5) { try $0.write(contentsOf: Data("after".utf8)) }
            }
            let plan = try interruptUndo(update)
            let original = slots(plan) + "/0.old"
            try move(original, "detached")

            XCTAssertThrowsError(try plan.undo()) { XCTAssertEqual($0 as? DeckFileError, .recovery) }
            XCTAssertEqual(try DeckFilePlan.latest(root)?.id, plan.id)
            if action == "delete" {
                XCTAssertNil(try root.stamp(DeckFilePath(target)))
            } else {
                XCTAssertEqual(try read(target), "after")
            }
            try move("detached", original)
            try XCTUnwrap(DeckFilePlan.latest(root)).undo()
            XCTAssertEqual(try read(target), "before")
            if action == "move" { XCTAssertEqual(try read("incoming"), "after") }
            XCTAssertNil(try DeckFilePlan.latest(root))
        }
    }

    func testResumeCommitInterruptedAfterBackingUpOriginal() throws {
        try write("game.dat", "before")
        try write("other.dat", "unchanged")
        let plan = try batch("game.dat", "other.dat").finish()
        let dir = slots(plan)
        // Stop after the first backup, before either staged file has been installed.
        try JSONEncoder().encode(plan.record).write(to: url(dir + "/pending"))
        try move("game.dat", dir + "/0.old")
        try write("other.dat", "later save")

        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try read("game.dat"), "before")
        XCTAssertEqual(try read("other.dat"), "later save")
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testResumeUndoWithReturnedSubtreeAndOutstandingBackup() throws {
        try write("game.dat", "before")
        let plan = try interruptUndo(batch("mod/menu", "game.dat", "mod/text/help"))
        let dir = slots(plan)
        // Reverse the last transfers, stopping just before restoring 2.old.
        try move("mod/text/help", dir + "/4.in")
        try move("mod/text", dir + "/3.in")
        try move("game.dat", dir + "/2.in")
        try write("game.dat", "new save")

        XCTAssertThrowsError(try plan.undo()) { XCTAssertEqual($0 as? DeckFileError, .recovery) }
        XCTAssertEqual(try read("game.dat"), "new save")
        XCTAssertEqual(try read("mod/menu"), "after")
        try move("game.dat", "saved.dat")

        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try read("game.dat"), "before")
        XCTAssertEqual(try read("saved.dat"), "new save")
        XCTAssertNil(try root.stamp(DeckFilePath("mod")))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }
}
