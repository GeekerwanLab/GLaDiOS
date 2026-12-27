// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class FileUndoCleanupTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var game: URL!
    private var root: DeckFileRoot!
    private var slots: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = base.appendingPathComponent("Demo")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        root = try DeckFileRoot(base: base, relative: DeckFilePath("Demo"), windows: "C:\\Games\\Demo")
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func slot(_ name: String) -> URL { slots.appendingPathComponent(name) }

    private func rollBackFiles() throws {
        let batch = try DeckFileBatch(root, title: "Demo")
        for name in ["a", "b"] {
            try batch.file(DeckFilePath(name), size: 1) { try $0.write(contentsOf: Data(name.utf8)) }
        }
        let plan = try batch.finish()
        try plan.commit(overwrite: true)
        slots = game.appendingPathComponent(DeckFilePath.vault + "/" + plan.id.uuidString)
        try fm.moveItem(at: slot("done"), to: slot("pending"))
        try fm.moveItem(at: game.appendingPathComponent("b"), to: slot("1.in"))
        if fm.fileExists(atPath: slot("1.old").path) {
            try fm.moveItem(at: slot("1.old"), to: game.appendingPathComponent("b"))
        }
        try fm.moveItem(at: game.appendingPathComponent("a"), to: slot("0.in"))
    }

    func testResumePartialCleanupPreservesNewSave() throws {
        try rollBackFiles()
        try fm.moveItem(at: slot("pending"), to: slot("cleaning"))
        try fm.removeItem(at: slot("0.in"))
        let save = game.appendingPathComponent("a")
        try Data("new save".utf8).write(to: save)

        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertTrue(plan.interrupted)
        XCTAssertFalse(plan.discarding)
        XCTAssertThrowsError(try DeckFileBatch(root, title: "Next"))
        plan.discard()
        XCTAssertEqual(try Data(contentsOf: slot("1.in")), Data("b".utf8))
        try plan.undo()
        XCTAssertEqual(try Data(contentsOf: save), Data("new save".utf8))
        XCTAssertFalse(fm.fileExists(atPath: slots.path))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testChangedSlotRetainsReceiptAndRestoredFileUntilRetry() throws {
        let restored = game.appendingPathComponent("b")
        try Data("original".utf8).write(to: restored)
        try rollBackFiles()
        // Let undo itself publish the cleanup marker before it encounters the changed slot.
        let input = base.appendingPathComponent("input")
        try fm.moveItem(at: slot("1.in"), to: input)
        try Data("other".utf8).write(to: slot("1.in"))

        let plan = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertThrowsError(try plan.undo())
        XCTAssertEqual(try Data(contentsOf: slot("1.in")), Data("other".utf8))
        XCTAssertFalse(fm.fileExists(atPath: slot("pending").path))
        XCTAssertTrue(fm.fileExists(atPath: slot("cleaning").path))
        try fm.removeItem(at: slot("1.in"))
        try fm.moveItem(at: input, to: slot("1.in"))
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try Data(contentsOf: restored), Data("original".utf8))
        XCTAssertFalse(fm.fileExists(atPath: slots.path))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testNonemptyInputDirectoryKeepsCleanupRetryable() throws {
        let batch = try DeckFileBatch(root, title: "Demo")
        try batch.directory(DeckFilePath("mod"))
        let plan = try batch.finish()
        try plan.commit(overwrite: false)
        slots = game.appendingPathComponent(DeckFilePath.vault + "/" + plan.id.uuidString)
        try fm.moveItem(at: slot("done"), to: slot("pending"))
        try fm.moveItem(at: game.appendingPathComponent("mod"), to: slot("0.in"))
        try fm.moveItem(at: slot("pending"), to: slot("cleaning"))
        let extra = slot("0.in/extra")
        try Data("keep".utf8).write(to: extra)

        let cleanup = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertThrowsError(try cleanup.undo())
        XCTAssertEqual(try Data(contentsOf: extra), Data("keep".utf8))
        XCTAssertTrue(fm.fileExists(atPath: slot("cleaning").path))
        try fm.removeItem(at: extra)
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertFalse(fm.fileExists(atPath: slots.path))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testLegacyRemainderWithoutReceiptIsIgnored() throws {
        try rollBackFiles()
        try fm.removeItem(at: slot("pending"))
        try fm.removeItem(at: slot("0.in"))
        XCTAssertNil(try DeckFilePlan.latest(root))
        XCTAssertEqual(try Data(contentsOf: slot("1.in")), Data("b".utf8))
    }
}
