// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine

/// Only the UI actor may authorize a change. I/O, hashes and extraction all
/// run off the UI actor. A plan waiting for an overwrite decision holds
/// no destination files open and has changed none of them.
@MainActor final class DeckFileModel: ObservableObject {
    struct Clipboard {
        let item: DeckFileItem
        let moving: Bool
    }

    let game: BCDGame
    @Published private(set) var root: DeckFileRoot?
    let filter = DeckFileFilter()
    var path: DeckFilePath { filter.snapshot.path }
    @Published private(set) var free: Int64?
    @Published private(set) var skipped = 0
    @Published private(set) var history: DeckFilePlan?
    @Published private(set) var progress: String?
    @Published private(set) var feedback: String?
    @Published private(set) var problem: String?
    @Published var notice: String?
    @Published var pending: DeckFilePlan?
    @Published var clipboard: Clipboard?
    private var completion: (() -> Void)?
    private var cancelWorker: (() -> Void)?
    private var stageID: UUID?

    init(_ game: BCDGame) { self.game = game }

    private(set) var busy = false
    var canStop: Bool { cancelWorker != nil }
    var writable: Bool { root != nil && !busy && history?.interrupted != true && pending == nil && problem == nil }
    var windows: String { root?.windowsPath(path) ?? "" }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private enum WorkKind { case operation, listing, writeRefresh }

    private func work<T: Sendable>(_ label: String, kind: WorkKind = .operation,
                                   _ operation: @escaping @Sendable () throws -> T,
                                   then: @escaping (T) -> Void) {
        guard !busy else { return }
        let worker = Task.detached(priority: .userInitiated) { try operation() }
        busy = true
        if kind != .writeRefresh { cancelWorker = { worker.cancel() } }
        progress = label
        feedback = nil
        Task {
            var result = await worker.result
            // Stop may reach the main actor after a reader returns its snapshot.
            // Completed writes must still publish their receipts.
            if kind == .listing, worker.isCancelled, case .success = result {
                result = .failure(CancellationError())
            }
            cancelWorker = nil
            busy = false
            progress = nil
            switch result {
            case .success(let value): then(value)
            case .failure(let error):
                self.stageID = nil
                self.completion = nil
                if self.root == nil || kind == .writeRefresh {
                    self.problem = DeckFileError.text(error)
                } else if error is CancellationError { self.feedback = "已取消" }
                else { self.notice = DeckFileError.text(error) }
                if error as? DeckFileError == .recovery { self.load(self.path) }
            }
        }
    }

    func stop() {
        // A finished batch may already have returned a plan awaiting the UI actor.
        stageID = nil
        cancelWorker?()
    }

    func load(_ to: DeckFilePath = .root, note: String? = nil, afterCommit: Bool = false) {
        guard !busy, pending == nil else { return }
        if afterCommit { history = nil }
        let location: DeckFileRoot
        do {
            location = try DeckGameFiles.open(game)
            if let root, !root.matches(location) && !to.isRoot { throw DeckFileError.changed }
        } catch {
            problem = DeckFileError.text(error)
            return
        }
        // Once a write succeeds, finish publishing its listing and receipt together.
        work("正在读取文件", kind: afterCommit ? .writeRefresh : .listing, {
            let listing = try location.list(to)
            try Task.checkCancellation()
            let receipt = Result { try DeckFilePlan.latest(location) }
            try Task.checkCancellation()
            let snapshot = DeckFileFilter.Snapshot(listing.items, at: to)
            return (listing, snapshot, receipt)
        }) { [self] listing, snapshot, receipt in
            if let root, !root.matches(location) { clipboard = nil }
            root = location
            problem = nil
            filter.replace(snapshot)
            free = listing.free
            skipped = listing.skipped
            feedback = note
            switch receipt {
            case .success(let value): history = value
            case .failure: history = nil; problem = DeckFileError.recovery.localizedDescription
            }
        }
    }

    func available() throws -> DeckFileRoot {
        guard let root, !busy, !historyPending, problem == nil else { throw DeckFileError.busy }
        try DeckGameFiles.validate(game.id, root)
        return root
    }
    private var historyPending: Bool { history?.interrupted == true }

    func hash(_ item: DeckFileItem) {
        guard let root else { return }
        work("正在计算 SHA-256", { try root.sha256(item) }) { [self] hash in
            notice = "\(item.name)\nSHA-256\n\(hash)"
        }
    }

    func stage(_ title: String, onSuccess: (() -> Void)? = nil,
               operation: @escaping @Sendable (DeckFileBatch, DeckFilePath) throws -> Void) {
        do {
            guard pending == nil else { throw DeckFileError.busy }
            let root = try available()
            let folder = path
            let id = UUID()
            stageID = id
            completion = onSuccess
            let update: DeckFileBatch.Progress = { [weak self] amount in
                Task { @MainActor in
                    guard let self, self.stageID == id else { return }
                    self.progress = title + " · " + Self.size(amount)
                }
            }
            work(title, {
                let batch = try DeckFileBatch(root, title: title, progress: update)
                try operation(batch, folder)
                return try batch.finish()
            }) { [self] plan in
                guard stageID == id else { discard(plan); return }
                stageID = nil
                if plan.conflicts.isEmpty { commit(plan, overwrite: false) }
                else { pending = plan }
            }
        } catch { notice = DeckFileError.text(error) }
    }

    func receive(_ files: [DeckPickedFile], shared: Bool = false) {
        guard !files.isEmpty else { return }
        stage("导入文件", onSuccess: {
            if shared { DeckFileInbox.shared.remove(files) }
        }) { batch, to in
            for file in files {
                try Task.checkCancellation()
                try file.stage(in: batch, to: to)
            }
        }
    }

    func paste(name: String) {
        guard let clip = clipboard else { return }
        stage(clip.moving ? "移动" : "复制", onSuccess: { [weak self] in self?.clipboard = nil }) { batch, to in
            let target = try to.child(name)
            if clip.moving { try batch.relocate(clip.item, to: target) }
            else { try batch.copy(clip.item, to: target) }
        }
    }

    func commit(_ plan: DeckFilePlan, overwrite: Bool) {
        do {
            guard try available().matches(plan.root) else { throw DeckFileError.changed }
            pending = nil
            work("正在写入，可在完成后撤销", {
                do { try plan.commit(overwrite: overwrite) }
                catch { plan.discard(); throw error }
            }) { [self] in
                let callback = completion
                completion = nil
                callback?()
                load(path, note: "\(plan.record.title)完成 · 共 \(plan.count) 项", afterCommit: true)
            }
        } catch {
            discard(plan)
            notice = DeckFileError.text(error)
        }
    }

    func discard(_ plan: DeckFilePlan) {
        pending = nil
        completion = nil
        work("正在清理临时文件", { plan.discard() }) { [self] in load(path, note: "已取消，原文件保留") }
    }

    func undo(_ plan: DeckFilePlan) {
        do {
            guard !busy, plan.id == history?.id else { throw DeckFileError.changed }
            try DeckGameFiles.validate(game.id, plan.root)
            work("正在恢复原件，请勿拔下存储设备", {
                guard try DeckFilePlan.latest(plan.root)?.id == plan.id else { throw DeckFileError.changed }
                try plan.undo()
            }) { [self] in
                clipboard = nil
                load(.root, note: "已恢复「\(plan.record.title)」之前的文件", afterCommit: true)
            }
        } catch { notice = DeckFileError.text(error) }
    }

    func removeBackup(_ plan: DeckFilePlan) {
        do {
            guard !busy, plan.id == history?.id, !plan.interrupted || plan.discarding else {
                throw DeckFileError.changed
            }
            try DeckGameFiles.validate(game.id, plan.root)
            work("正在清理备份，请勿拔下存储设备", {
                try plan.discardBackup()
            }) { [self] in
                load(path, note: "已清理「\(plan.record.title)」的备份，保留当前文件", afterCommit: true)
            }
        } catch { notice = DeckFileError.text(error) }
    }
}
