// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class FileBackupTreeTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var game: URL!
    private var root: DeckFileRoot!
    private var slots: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = base.appendingPathComponent("Game")
        try fm.createDirectory(at: game.appendingPathComponent("old/sub"), withIntermediateDirectories: true)
        try Data("progress".utf8).write(to: game.appendingPathComponent("old/sub/value"))
        try Data("more".utf8).write(to: game.appendingPathComponent("old/sub/other"))
        root = try DeckFileRoot(base: base, relative: DeckFilePath("Game"), windows: "C:\\Game")
        let path = try DeckFilePath("old")
        let batch = try DeckFileBatch(root, title: "Delete")
        try batch.relocate(.init(path: path, stamp: XCTUnwrap(root.stamp(path))), to: nil)
        let plan = try batch.finish()
        try plan.commit(overwrite: false)
        slots = game.appendingPathComponent(DeckFilePath.vault + "/" + plan.id.uuidString)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func checkMissingMember(_ marker: String) throws {
        let receipt = slots.appendingPathComponent(marker)
        let original = try Data(contentsOf: receipt)
        let member = slots.appendingPathComponent("0.old/sub/value")
        let saved = base.appendingPathComponent("value")
        try fm.moveItem(at: member, to: saved)
        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertThrowsError(try plan.undo())
        XCTAssertNil(try root.stamp(DeckFilePath("old")))
        XCTAssertEqual(try Data(contentsOf: receipt), original)
        XCTAssertEqual(try Data(contentsOf: slots.appendingPathComponent("0.old/sub/other")), Data("more".utf8))

        try fm.moveItem(at: saved, to: member)
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("old/sub/value")), Data("progress".utf8))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testUndoKeepsIncompleteBackupAndDoneReceipt() throws {
        try checkMissingMember("done")
    }

    func testInterruptedUndoKeepsIncompleteBackupAndPendingReceipt() throws {
        try fm.moveItem(at: slots.appendingPathComponent("done"), to: slots.appendingPathComponent("pending"))
        try checkMissingMember("pending")
    }

    func testMissingPendingDirectoryRequiresOneCopyBeforeRemovingReceipt() throws {
        let pending = slots.appendingPathComponent("pending")
        try fm.moveItem(at: slots.appendingPathComponent("done"), to: pending)
        let saved = base.appendingPathComponent("saved")
        try fm.moveItem(at: slots.appendingPathComponent("0.old"), to: saved)
        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertThrowsError(try plan.undo()) { XCTAssertEqual($0 as? DeckFileError, .recovery) }
        XCTAssertTrue(fm.fileExists(atPath: pending.path))

        // A previous recovery may have put the directory back before it stopped.
        try fm.moveItem(at: saved, to: game.appendingPathComponent("old"))
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("old/sub/value")), Data("progress".utf8))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testUndoRejectsChangedMemberWithSameName() throws {
        let member = slots.appendingPathComponent("0.old/sub/value")
        try Data("partial".utf8).write(to: member)
        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertThrowsError(try plan.undo())
        XCTAssertEqual(try Data(contentsOf: member), Data("partial".utf8))
        XCTAssertEqual(try DeckFilePlan.latest(root)?.id, plan.id)
    }

    func testUndoAcceptsLegacyReceiptWithoutInventory() throws {
        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        var change = try XCTUnwrap(plan.record.changes.first)
        change.tree = nil
        let legacy = DeckFilePlan.Record(title: plan.record.title, created: plan.record.created, changes: [change])
        try JSONEncoder().encode(legacy).write(to: slots.appendingPathComponent("done"))
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("old/sub/value")), Data("progress".utf8))
    }
}
