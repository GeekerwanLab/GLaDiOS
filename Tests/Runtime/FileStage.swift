// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Combine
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
        model.stage(.receive, onSuccess: { completed = true }) { batch, path in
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
        check(model.pending == nil && slots.isEmpty && model.writable && model.feedback?.contains(deckText("取消", "Canceled")) == true,
              "cancel \(name) · pending=\(model.pending != nil) slots=\(slots.count)")
    }

    static func confirm(_ base: URL) async throws {
        let model = try await fixture(base, name: "confirmed")
        let folder = model.game.root.url
        let file = folder.appendingPathComponent("item")
        try Data([1]).write(to: file)
        var completed = 0
        let previous = OSAllocatedUnfairLock(uncheckedState: DeckFileBatch?.none)
        model.stage(.receive, onSuccess: { completed += 1 }) { batch, path in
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
              model.feedback?.contains(deckText("完成", "complete")) == true, "stop after commit reports success once")

        let resume = DispatchSemaphore(value: 0)
        model.stage(.copy) { batch, path in
            try batch.directory(path.child("next"))
            // Cross the real report throttle before parking the worker.
            Thread.sleep(forTimeInterval: 0.13)
            batch.progress(3)
            guard resume.wait(timeout: .now() + 5) == .success else { throw DeckFileError.busy }
        }
        try await wait { model.progress != DeckFilePlan.Operation.copy.displayTitle }
        let active = model.progress
        check(active == DeckFilePlan.Operation.copy.displayTitle + " · " + DeckFileModel.size(3), "current progress updates the title")
        // Replay the previous batch's callback, then drain the main queue with the gate still closed.
        previous.withLockUnchecked { $0!.progress(9) }
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        check(model.progress == active, "after late progress · \(model.progress ?? "nil")")
        model.stop()
        resume.signal()
        try await idle(model)
        check(model.feedback == deckText("已取消", "Canceled") && model.history?.id == plan.id, "stop before finish keeps prior history")
        model.undo(plan)
        try await idle(model)
        let restored = try Data(contentsOf: file)
        check(restored == Data([1]) && model.history == nil, "undo restores the original")

        model.stage(.move, onSuccess: { completed += 1 }) { batch, path in
            try batch.directory(path.child("next"), requireNew: true)
        }
        try await idle(model)
        check(completed == 2 && model.history?.record.title == DeckFilePlan.Operation.move.rawValue &&
              fm.fileExists(atPath: folder.appendingPathComponent("next").path), "fresh stage can auto-commit")
    }

    static func refresh(_ base: URL) async throws {
        let model = try await fixture(base, name: "refresh")
        model.stage(.receive) { batch, path in
            try batch.file(path.child("a"), size: 1) { try $0.write(contentsOf: Data([1])) }
        }
        try await idle(model)
        check(model.history?.record.title == DeckFilePlan.Operation.receive.rawValue && model.filter.rows.count == 1, "first listing and receipt")

        var completed = 0
        var stops = 0
        let token = model.$progress.sink { progress in
            guard completed > 0, progress != nil else { return }
            stops += 1
            check(model.busy && !model.canStop, "post-commit read stays busy without offering cancellation")
            model.stop()
        }
        model.stage(.copy, onSuccess: { completed += 1 }) { batch, path in
            for name in ["b", "c"] {
                try batch.file(path.child(name), size: 1) { try $0.write(contentsOf: Data([2])) }
            }
        }
        try await idle(model)
        token.cancel()
        let latest = try DeckFilePlan.latest(model.game.root)
        check(stops == 1 && completed == 1 && model.feedback?.contains(deckText("完成", "complete")) == true,
              "stop during automatic refresh preserves success")
        check(model.writable && model.filter.rows.map(\.name) == ["a", "b", "c"] &&
              latest?.record.title == DeckFilePlan.Operation.copy.rawValue && model.history?.id == latest?.id, "listing matches latest receipt")
        try Data().write(to: model.game.root.url.appendingPathComponent("d"))
        model.load(model.path)
        check(model.canStop, "manual refresh allows cancellation")
        model.stop()
        try await idle(model)
        check(model.writable && model.history?.id == latest?.id && model.feedback == deckText("已取消", "Canceled") &&
              model.filter.rows.map(\.name) == ["a", "b", "c"], "cancelled refresh keeps the listing and receipt")

        let reopened = DeckFileModel(model.game)
        reopened.load()
        check(reopened.root == nil && reopened.canStop, "first read waits for a snapshot and allows cancellation")
        reopened.stop()
        try await wait { !reopened.busy }
        check(reopened.root == nil && reopened.problem == DeckFileError.text(CancellationError()) &&
              !reopened.writable && reopened.history == nil, "cancelled first read offers retry")
        reopened.load()
        try await idle(reopened)
        check(reopened.writable && reopened.filter.rows.count == 4 && reopened.history?.id == latest?.id,
              "manual read restores the listing and receipt")
    }

    static func cancelNavigation(_ base: URL) async throws {
        let model = try await fixture(base, name: "navigation")
        let parent = try DeckFilePath("parent")
        let child = try parent.child("child")
        try fm.createDirectory(at: model.game.root.url.appendingPathComponent(child.string), withIntermediateDirectories: true)
        model.load(parent)
        try await idle(model)
        model.filter.query = "chi"
        // No actor yield between starting the empty read and pressing Cancel.
        model.load(child)
        check(model.busy && model.canStop && model.progress != nil, "navigation offers cancellation")
        model.stop()
        try await idle(model)
        check(model.writable && model.path == parent && model.feedback == deckText("已取消", "Canceled") &&
              model.filter.query == "chi" && model.filter.rows.map(\.name) == ["child"],
              "cancelled navigation preserves the visible path, filter and rows")
        model.load(child)
        try await idle(model)
        model.stop()
        check(model.path == child && model.filter.query.isEmpty && model.filter.rows.isEmpty &&
              model.feedback == nil, "stop after publication leaves completed navigation intact")
    }

    static func replacedFolder(_ base: URL) async throws {
        let model = try await fixture(base, name: "replaced")
        let volume = try model.game.root.url.resourceValues(forKeys: [.volumeSupportsPersistentIDsKey])
        guard volume.volumeSupportsPersistentIDs == true else { return }
        let folder = model.game.root.url.appendingPathComponent("Mods")
        let moved = base.appendingPathComponent("old")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        model.load()
        try await idle(model)
        let stale = model.filter.rows[0]
        try fm.moveItem(at: folder, to: moved)
        try fm.createDirectory(at: folder.appendingPathComponent("Mods"), withIntermediateDirectories: true)
        model.enter(stale)
        try await wait { !model.busy }
        check(model.path.isRoot && model.problem == DeckFileError.changed.localizedDescription && !model.writable,
              "an old row cannot open the replacement folder")
        model.load()
        try await idle(model)
        model.enter(model.filter.rows[0])
        try await idle(model)
        model.enter(model.filter.rows[0])
        try await idle(model)
        let child = model.path
        try fm.moveItem(at: folder, to: base.appendingPathComponent("replacement"))
        try fm.moveItem(at: moved, to: folder)
        model.menuUp!()
        try await wait { !model.busy }
        check(model.path == child && model.problem == DeckFileError.changed.localizedDescription &&
              !model.writable && model.returnTarget == nil, "Up cannot switch to a replacement parent")
        model.load()
        try await idle(model)
        check(model.path.isRoot && model.writable && model.filter.rows.first?.stamp == stale.stamp,
              "reopen recovers at the current game folder")
    }

    static func finishHistory(_ base: URL, undo: Bool) async throws {
        let name = undo ? "undo" : "remove-backup"
        let model = try await fixture(base, name: name)
        model.stage(.folder) { batch, path in try batch.directory(path.child("item")) }
        try await idle(model)
        guard let plan = model.history else { fatalError("Missing receipt") }
        var operations = 0
        let token = model.$progress.sink { progress in
            guard progress != nil else { return }
            operations += 1
            if operations == 2 {
                check(model.busy && !model.canStop, "\(name) finishes with a protected read")
                model.stop()
            }
        }
        if undo { model.undo(plan) } else { model.removeBackup(plan) }
        try await idle(model)
        token.cancel()
        let latest = try DeckFilePlan.latest(model.game.root)
        check(operations == 2 && model.writable && latest == nil && model.history == nil &&
              model.filter.rows.count == (undo ? 0 : 1), "\(name) publishes the final listing and receipt")
    }

    static func missingFolder(_ base: URL) async throws {
        let model = try await fixture(base, name: "moved")
        model.stage(.folder) { batch, path in try batch.directory(path.child("child")) }
        try await idle(model)
        model.load(try DeckFilePath("child"))
        try await idle(model)
        let root = model.game.root.url
        // Another writer moves the directory between a successful write and its refresh.
        model.stage(.saveDownload, onSuccess: {
            try! fm.moveItem(at: root.appendingPathComponent("child"), to: root.appendingPathComponent("renamed"))
        }) { batch, path in try batch.directory(path.child("item")) }
        try await wait { !model.busy }
        check(model.problem != nil && !model.writable && model.history == nil,
              "failed refresh blocks writes and hides the old receipt")
        model.notice = nil
        model.load()
        try await idle(model)
        check(model.writable && model.history?.record.title == DeckFilePlan.Operation.saveDownload.rawValue &&
              model.filter.rows.map(\.name) == ["renamed"], "reopen shows the committed change")
    }

    static func run() async throws {
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: base) }
        try await cancel(base, conflict: false)
        try await cancel(base, conflict: true)
        try await confirm(base)
        try await refresh(base)
        try await cancelNavigation(base)
        try await replacedFolder(base)
        try await finishHistory(base, undo: true)
        try await finishHistory(base, undo: false)
        try await missingFolder(base)
    }

    static func main() async throws {
        try await run()
        if failures > 0 { exit(1) }
    }
}
