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
    private var menuID = UUID()
    // One identity per visited level, never a retained listing or a row number.
    private var folders: [DeckFileItem] = []
    @Published private var returning: DeckFilePath?

    var returnTarget: DeckFilePath? {
        guard writable, filter.requestID == nil, filter.query.isEmpty,
              let returning, returning.parent == path else { return nil }
        return returning
    }

    func cancelReturn() {
        if returning != nil { returning = nil }
    }

    func enter(_ folder: DeckFileItem) {
        guard folder.folder, folder.path.parent == path else { return }
        read(folder.path, entering: folder)
    }

    // A menu can outlive its folder or a cancelled read of the same path.
    var menuUp: (() -> Void)? {
        guard !path.isRoot, !busy, pending == nil, problem == nil else { return nil }
        return { [weak self, menuID] in
            guard let self, self.menuID == menuID, self.problem == nil else { return }
            self.up()
        }
    }

    func up() {
        guard !path.isRoot else { return }
        read(path.parent, leaving: folders.last)
    }

    init(_ game: BCDGame) { self.game = game }

    private(set) var busy = false
    var canStop: Bool { cancelWorker != nil }
    var writable: Bool { root != nil && !busy && history?.interrupted != true && pending == nil && problem == nil }
    var windows: String { root?.windowsPath(path) ?? "" }

    static func size(_ bytes: Int64, in language: DeckLanguage = .current) -> String {
        ByteCountFormatStyle(style: .file, allowedUnits: bytes < 1_000 ? .bytes : .all,
                             spellsOutZero: false, locale: language.locale).format(bytes)
    }

    private enum WorkKind { case operation, listing, writeRefresh }

    private func work<T: Sendable>(_ label: String, kind: WorkKind = .operation,
                                   _ operation: @escaping @Sendable () throws -> T,
                                   then: @escaping (T) -> Void) {
        guard !busy else { return }
        let worker = Task.detached(priority: .userInitiated) { try operation() }
        menuID = UUID()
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
                self.cancelReturn()
                self.stageID = nil
                self.completion = nil
                if self.root == nil || kind == .writeRefresh ||
                    (kind == .listing && error as? DeckFileError == .changed) {
                    self.problem = DeckFileError.text(error)
                } else if error is CancellationError { self.feedback = deckText("已取消", "Canceled") }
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
        read(to, note: note, afterCommit: afterCommit)
    }

    private func read(_ to: DeckFilePath, entering: DeckFileItem? = nil, leaving: DeckFileItem? = nil,
                      note: String? = nil, afterCommit: Bool = false) {
        guard !busy, pending == nil else { return }
        cancelReturn()
        if afterCommit { history = nil }
        let location: DeckFileRoot
        do {
            location = try DeckGameFiles.open(game)
            if let root, !root.matches(location), !to.isRoot || leaving != nil { throw DeckFileError.changed }
        } catch {
            problem = DeckFileError.text(error)
            return
        }
        let expected = entering?.stamp ?? (leaving == nil ? nil : folders.dropLast().last?.stamp)
        if leaving?.path == path { returning = leaving?.path }
        // Once a write succeeds, finish publishing its listing and receipt together.
        work(deckText("正在读取文件", "Reading files…"), kind: afterCommit ? .writeRefresh : .listing, {
            let listing = try location.list(to, forDisplay: true, expecting: expected)
            try Task.checkCancellation()
            let receipt = Result { try DeckFilePlan.latest(location) }
            try Task.checkCancellation()
            let snapshot = DeckFileFilter.Snapshot(listing.items, at: to)
            let found = leaving.map { folder in
                listing.items.contains { $0.stamp == folder.stamp && $0.path == folder.path }
            } ?? false
            return (listing, snapshot, receipt, found)
        }) { [self] listing, snapshot, receipt, found in
            if let root, !root.matches(location) {
                clipboard = nil
                folders.removeAll()
                cancelReturn()
            } else if let entering {
                folders.append(entering)
            } else if leaving?.path == path {
                folders.removeLast()
            } else if to != path {
                folders.removeAll()
            }
            if !found { cancelReturn() }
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
        work(deckText("正在计算 SHA-256", "Calculating SHA-256…"), { try root.sha256(item) }) { [self] hash in
            notice = "\(item.name)\nSHA-256\n\(hash)"
        }
    }

    func stage(_ kind: DeckFilePlan.Operation, onSuccess: (() -> Void)? = nil,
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
                    self.progress = kind.displayTitle + " · " + Self.size(amount)
                }
            }
            work(kind.displayTitle, {
                let batch = try DeckFileBatch(root, title: kind.rawValue, progress: update)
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
        stage(.receive, onSuccess: {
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
        stage(clip.moving ? .move : .copy, onSuccess: { [weak self] in self?.clipboard = nil }) { batch, to in
            let target = try to.child(name)
            if clip.moving { try batch.relocate(clip.item, to: target) }
            else { try batch.copy(clip.item, to: target) }
        }
    }

    func commit(_ plan: DeckFilePlan, overwrite: Bool) {
        do {
            guard try available().matches(plan.root) else { throw DeckFileError.changed }
            pending = nil
            work(deckText("正在写入，可在完成后撤销", "Writing files… You can undo this when it finishes."), {
                do { try plan.commit(overwrite: overwrite) }
                catch { plan.discard(); throw error }
            }) { [self] in
                let callback = completion
                completion = nil
                callback?()
                load(path, note: deckText("\(plan.record.displayTitle)完成 · 共 \(plan.count) 项", "\(plan.record.displayTitle) complete · Items: \(plan.count)"), afterCommit: true)
            }
        } catch {
            discard(plan)
            notice = DeckFileError.text(error)
        }
    }

    func discard(_ plan: DeckFilePlan) {
        pending = nil
        completion = nil
        work(deckText("正在清理临时文件", "Removing temporary files…"), { plan.discard() }) { [self] in load(path, note: deckText("已取消，原文件保留", "Canceled. Original files kept.")) }
    }

    func undo(_ plan: DeckFilePlan) {
        do {
            guard !busy, plan.id == history?.id else { throw DeckFileError.changed }
            try DeckGameFiles.validate(game.id, plan.root)
            work(deckText("正在恢复原件，请勿拔下存储设备", "Restoring originals… Keep the drive connected."), {
                guard try DeckFilePlan.latest(plan.root)?.id == plan.id else { throw DeckFileError.changed }
                try plan.undo()
            }) { [self] in
                clipboard = nil
                load(.root, note: deckText("已恢复「\(plan.record.displayTitle)」之前的文件", "Restored files to their state before “\(plan.record.displayTitle)”."), afterCommit: true)
            }
        } catch { notice = DeckFileError.text(error) }
    }

    func removeBackup(_ plan: DeckFilePlan) {
        do {
            guard !busy, plan.id == history?.id, !plan.interrupted || plan.discarding else {
                throw DeckFileError.changed
            }
            try DeckGameFiles.validate(game.id, plan.root)
            work(deckText("正在清理备份，请勿拔下存储设备", "Removing backups… Keep the drive connected."), {
                try plan.discardBackup()
            }) { [self] in
                load(path, note: deckText("已清理「\(plan.record.displayTitle)」的备份，保留当前文件", "Removed the backup for “\(plan.record.displayTitle)”. Current files kept."), afterCommit: true)
            }
        } catch { notice = DeckFileError.text(error) }
    }
}
