// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import Darwin

/// One small sidecar per GameProfile. Keep compatibility files independently
/// decodable and prevent a late background analysis from undoing a reset,
/// an edit or a newer launch. No lock is held while scanning the log.
struct DeckTuneStore {
    enum Failure: Error { case changed, invalid }
    private static let lock = NSLock()
    private static let limit = 192 * 1024
    let url: URL
    private let translatorIdentity: String?

    init(url: URL, translatorIdentity: String? = nil) {
        self.url = url
        self.translatorIdentity = translatorIdentity
    }

    private func read() throws -> DeckTuneSearch {
        // Never use cached URLResourceValues after atomic replacement. Check
        // and read the same descriptor, even if the path changes meanwhile.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd == -1 && errno == ENOENT { return DeckTuneSearch() }
        guard fd >= 0 else { throw Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...Int64(Self.limit)).contains(info.st_size),
              let data = try file.read(upToCount: Self.limit + 1), data.count == info.st_size
        else { throw Failure.invalid }
        var state = try JSONDecoder().decode(DeckTuneSearch.self, from: data)
        guard state.history.count <= DeckTuneSearch.historyLimit,
              (state.fexHistory?.count ?? 0) <= DeckTuneSearch.historyLimit,
              state.wins.count <= DeckTuneOption.allCases.count,
              state.tried.count <= DeckTuneOption.allCases.count else { throw Failure.invalid }
        // An older build could leave the previous ID on a disabled search.
        // Only the current revision can still be completed by the analyzer.
        if let id = state.inFlight, id != state.revision { state.abandonTrial() }
        return state
    }

    func load() throws -> DeckTuneSearch {
        try Self.lock.withLock { try read() }
    }

    private func save(_ state: DeckTuneSearch) throws {
        let data = try JSONEncoder().encode(state)
        guard data.count <= Self.limit else { throw Failure.invalid }
        try data.write(to: url, options: .atomic)
    }

    func change(_ action: DeckTuneSearch.Action, expecting revision: UUID?) throws -> DeckTuneSearch {
        try Self.lock.withLock {
            var state = try read()
            guard state.revision == revision else { throw Failure.changed }
            // Recheck the disk record under the same lock as the write. A
            // controller callback can outlive the menu that offered a test.
            switch action {
            case .select, .skip, .startFEX, .approveFEX:
                guard !state.needsBaseline(for: translatorIdentity) else { throw Failure.changed }
            default: break
            }
            if state.activeRun != nil {
                // Always permit opting out, even if analysis was interrupted.
                guard action == .toggle && state.enabled else { throw Failure.changed }
                state.inFlight = nil
                state.fex?.running = nil
                state.clearPlan()
            }
            state.change(action)
            state.revision = UUID()
            try save(state)
            return state
        }
    }

    /// A launch can still fail during local setup or the asynchronous Dock
    /// handoff. Until begin(), even a one-shot approval stays on disk intact.
    struct Preparation {
        let run: DeckTuneRun
        fileprivate let store: DeckTuneStore
        fileprivate let revision: UUID?
        fileprivate let proposed: DeckTuneSearch

        // Retire the approval even if the edit is undone before a retry.
        // A power or thermal hold keeps the plan and must not consume it.
        func withdrawChangedExperiment(_ current: Preparation) throws {
            guard proposed.fex != nil, current.proposed.fex == nil,
                  current.revision == revision, current.store.url == store.url else { return }
            try DeckTuneStore.lock.withLock {
                var saved = try store.read()
                guard saved.revision == revision else { throw Failure.changed }
                saved.change(.cancelFEX)
                if current.proposed.wins == saved.wins && current.proposed.baseline == saved.baseline {
                    saved.profile = current.proposed.profile
                }
                saved.revision = UUID()
                try store.save(saved)
            }
        }

        func begin() throws -> DeckTuneRun {
            try DeckTuneStore.lock.withLock {
                guard try store.read().revision == revision else { throw Failure.changed }
                try store.save(proposed)
                return run
            }
        }
    }

    func prepare(_ profile: DeckTuneProfile, ask: Bool, repair: Bool, blocked: String?,
                 translator: @autoclosure () -> DeckTuneFEX.Context? = nil) throws -> Preparation {
        var state = try load()
        let revision = state.revision
        let run = state.prepare(profile, ask: ask, repair: repair, blocked: blocked,
                                translator: state.fex == nil ? nil : translator())
        return Preparation(run: run, store: self, revision: revision, proposed: state)
    }

    @discardableResult
    func finish(_ run: DeckTuneRun, sample: DeckTuneSample?, played: Bool,
                compatible: Bool, verified: Bool) throws -> DeckTuneEvent? {
        try Self.lock.withLock {
            var state = try read()
            guard let event = state.finish(run, sample: sample, played: played, compatible: compatible,
                                           verified: verified) else { return nil }
            try save(state)
            return event
        }
    }

    /// Ignore non-games without spending an attempt. A missing log after
    /// exporting an overlay must also disable the unverified settings.
    func cancel(_ id: UUID, lostLog: Bool = false) throws {
        try Self.lock.withLock {
            var state = try read()
            guard (state.fex?.running ?? state.revision) == id else { return }
            if lostLog && state.activeRun == id { state.abandonTrial() }
            state.inFlight = nil
            state.fex?.running = nil
            state.revision = UUID()
            try save(state)
        }
    }

    func reset() throws {
        try Self.lock.withLock {
            if unlink(url.path) != 0 && errno != ENOENT { throw Failure.invalid }
        }
    }
}
