// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import os

struct BCDGame {
    let root: DeckFileRoot
    var id: String { root.url.path }
}

@MainActor enum DeckGameFiles {
    static func open(_ game: BCDGame) throws -> DeckFileRoot { game.root }
    static func validate(_ id: String, _ root: DeckFileRoot) throws {
        guard id == root.url.path else { throw DeckFileError.changed }
    }
}

@main @MainActor enum FileStage {
    static let fm = FileManager.default
    static var failures = 0

    static func check(_ ok: Bool, _ label: String) {
        print(ok ? "PASS" : "FAIL", label)
        if !ok { failures += 1 }
    }

    static func fixture(_ base: URL, name: String) async throws -> DeckFileModel {
        try fm.createDirectory(at: base.appendingPathComponent(name), withIntermediateDirectories: false)
        let root = try DeckFileRoot(base: base, relative: DeckFilePath(name), windows: "C:\\Test")
        let model = DeckFileModel(BCDGame(root: root))
        model.load()
        try await idle(model)
        precondition(model.writable)
        return model
    }

    static func wait(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Worker timed out")
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    static func idle(_ model: DeckFileModel) async throws {
        try await wait { !model.busy }
        precondition(model.problem == nil && model.notice == nil)
    }

    // Keep the actor occupied until the worker reaches a specific milestone.
    static func waitWithoutYield(_ ready: () -> Bool) {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Missing worker milestone")
            Thread.sleep(forTimeInterval: 0.001)
        }
    }

    static func cancel(_ base: URL, conflict: Bool) async throws {
        let name = conflict ? "overwrite" : "new"
        let model = try await fixture(base, name: name)
        let folder = model.game.root.url
        let file = folder.appendingPathComponent("item")
        let original: Data? = conflict ? Data([1]) : nil
        try original?.write(to: file)
        var completed = false
        let released = OSAllocatedUnfairLock(uncheckedState: { false })
        model.stage(name, onSuccess: { completed = true }) { batch, path in
            try batch.file(path.child("item"), size: 1) { try $0.write(contentsOf: Data([2])) }
            // The worker owns the batch through finish(), but its result holds only the plan.
            released.withLockUnchecked { $0 = { [weak batch] in batch == nil } }
        }
        waitWithoutYield { released.withLockUnchecked { $0() } }
        precondition(model.busy)
        model.stop()
        try await idle(model)
        let slots = try fm.contentsOfDirectory(atPath: folder.appendingPathComponent(DeckFilePath.vault).path)
        let unchanged = conflict ? try Data(contentsOf: file) == original : !fm.fileExists(atPath: file.path)
        check(unchanged && !completed && model.history == nil,
              "cancel \(name) · unchanged=\(unchanged) completed=\(completed) history=\(model.history != nil)")
        check(model.pending == nil && slots.isEmpty && model.writable && model.feedback?.contains("取消") == true,
              "cancel \(name) · pending=\(model.pending != nil) slots=\(slots.count)")
    }

    static func confirm(_ base: URL) async throws {
        let model = try await fixture(base, name: "confirmed")
        let folder = model.game.root.url
        let file = folder.appendingPathComponent("item")
        try Data([1]).write(to: file)
        var completed = 0
        let previous = OSAllocatedUnfairLock(uncheckedState: DeckFileBatch?.none)
        model.stage("first", onSuccess: { completed += 1 }) { batch, path in
            try batch.file(path.child("item"), size: 1) { try $0.write(contentsOf: Data([2])) }
            previous.withLockUnchecked { $0 = batch }
        }
        try await idle(model)
        guard let plan = model.pending else { fatalError("Missing overwrite confirmation") }
        let done = folder.appendingPathComponent(DeckFilePath.vault).appendingPathComponent(plan.id.uuidString)
            .appendingPathComponent("done")
        model.commit(plan, overwrite: true)
        waitWithoutYield { fm.fileExists(atPath: done.path) }
        model.stop()
        try await idle(model)
        let written = try Data(contentsOf: file)
        check(written == Data([2]) && completed == 1 && model.history?.id == plan.id &&
              model.feedback?.contains("完成") == true, "stop after commit reports success once")

        let resume = DispatchSemaphore(value: 0)
        model.stage("second") { batch, path in
            try batch.directory(path.child("next"))
            // Cross the real report throttle before parking the worker.
            Thread.sleep(forTimeInterval: 0.13)
            batch.progress(3)
            guard resume.wait(timeout: .now() + 5) == .success else { throw DeckFileError.busy }
        }
        try await wait { model.progress != "second" }
        let active = model.progress
        check(active == "second · " + DeckFileModel.size(3), "current progress updates the title")
        // Replay the previous batch's callback, then drain the main queue with the gate still closed.
        previous.withLockUnchecked { $0!.progress(9) }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        check(model.progress == active, "after late progress · \(model.progress ?? "nil")")
        model.stop()
        resume.signal()
        try await idle(model)
        check(model.feedback == "已取消" && model.history?.id == plan.id, "stop before finish keeps prior history")
        model.undo(plan)
        try await idle(model)
        let restored = try Data(contentsOf: file)
        check(restored == Data([1]) && model.history == nil, "undo restores the original")

        model.stage("third", onSuccess: { completed += 1 }) { batch, path in
            try batch.directory(path.child("next"), requireNew: true)
        }
        try await idle(model)
        check(completed == 2 && model.history?.record.title == "third" &&
              fm.fileExists(atPath: folder.appendingPathComponent("next").path), "fresh stage can auto-commit")
    }

    static func run() async throws {
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        try await cancel(base, conflict: false)
        try await cancel(base, conflict: true)
        try await confirm(base)
    }

    static func main() async throws {
        try await run()
        if failures > 0 { exit(1) }
    }
}
