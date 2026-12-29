// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import Foundation

/// Display-only metadata. The launch path still matches the actual executable.
/// Keep filesystem work off the first library frame and out of gameplay.
@MainActor final class DeckSteamBadges {
    struct Query: Hashable, Sendable {
        let id: String
        let appID: Int
        let folder: String
        let profile: String
        let installed: Bool

        // GameProfile.stem hashes UTF-8. Canonically equivalent strings can
        // name different files, both during a refresh and in the cache.
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.appID == rhs.appID && lhs.installed == rhs.installed && lhs.id == rhs.id
                && samePath(lhs.folder, rhs.folder) && samePath(lhs.profile, rhs.profile)
        }

        private static func samePath(_ lhs: String, _ rhs: String) -> Bool {
            var lhs = lhs, rhs = rhs
            return lhs.withUTF8 { a in
                rhs.withUTF8 { b in
                    guard a.count == b.count else { return false }
                    guard let x = a.baseAddress, let y = b.baseAddress else { return a.isEmpty }
                    return memcmp(x, y, a.count) == 0
                }
            }
        }

        // Steam supplies one row per app ID. Compare paths only on a hit.
        func hash(into hasher: inout Hasher) { hasher.combine(appID) }
    }
    struct Flags: Equatable, Sendable {
        let recommended: Bool
        let autoTuned: Bool
    }

    // An uninstalled folder can only match by App ID or Steam folder.
    // For the badge we need existence, not the first matching rule.
    private struct FolderIndex {
        private var ids = Set<Int>()
        private var folders = Set<String>()

        init(_ rules: [GameRecommendationList.Rule]) {
            for rule in rules {
                guard let match = rule.match else { continue }
                ids.formUnion(match.steamAppIDs)
                folders.formUnion(match.steamFolders)
            }
        }

        func match(_ query: Query) -> Bool? {
            let path = query.folder.replacingOccurrences(of: "/", with: "\\").lowercased()
            let parts = path.split(separator: "\\")
            guard let last = parts.last, !last.hasSuffix(".exe") else { return nil }
            if ids.contains(query.appID) { return true }
            let name = String(last)
            return folders.contains(name) && GameRecommendations.steamCommonFolder(parts.map(String.init)) == name
        }
    }

    private struct Snapshot: Sendable {
        var rules: [GameRecommendationList.Rule] = []
        var files: Set<String>?
        var entries: [Query: (flags: Flags, hasFile: Bool)] = [:]
    }

    private typealias Publish = @MainActor ([String: Flags]) -> Void
    private var cache = Snapshot()
    private var active: [Query] = []
    private var worker: Task<Void, Never>?
    private var revision = 0
    private var pending: Publish?

    func cached(_ query: Query) -> Flags? { cache.entries[query]?.flags }

    func pause() {
        revision &+= 1
        worker?.cancel()
        worker = nil
        active = []
        cache = Snapshot()
        pending = nil
    }

    func refresh(_ queries: [Query], publish: @escaping @MainActor ([String: Flags]) -> Void) {
        guard !queries.isEmpty else { pause(); return }
        pending = publish
        if worker != nil, active == queries { return }
        worker?.cancel()
        revision &+= 1
        let ticket = revision
        active = queries
        worker = Task.detached(priority: .utility) { [weak self, cache] in
            guard let publish = await self?.begin(ticket),
                  let (result, changes) = Self.resolve(queries, previous: cache), !Task.isCancelled else { return }
            await self?.finish(result, changes: changes, ticket: ticket, publish: publish)
        }
    }

    // A burst before the worker starts needs just one read. Requests arriving
    // after this point may reflect new settings and need a follow-up pass.
    private func begin(_ ticket: Int) -> Publish? {
        guard revision == ticket else { return nil }
        defer { pending = nil }
        return pending
    }

    private func finish(_ result: Snapshot, changes: [String: Flags], ticket: Int, publish: @escaping Publish) {
        guard revision == ticket else { return }
        worker = nil
        cache = result
        let latest = pending ?? publish
        if pending != nil { refresh(active, publish: latest) }
        if !changes.isEmpty { latest(changes) }
    }

    private nonisolated static func resolve(_ queries: [Query], previous: Snapshot) -> (Snapshot, [String: Flags])? {
        guard !Task.isCancelled else { return nil }
        let list = GameRecommendations.active
        let sameRules = list.rules == previous.rules
        // A small refresh costs less than building both sets. Count only
        // rows we know are new and never keep the index across refreshes.
        let added = queries.count - (sameRules ? previous.entries.count : 0)
        lazy var index = FolderIndex(list.rules)
        // GameProfile.directory creates the folder. Look it up once, even
        // for a large library with very few saved tuning results.
        let names = AutoTune.enabled ? GameProfile.directory.flatMap {
            try? FileManager.default.contentsOfDirectory(atPath: $0.path)
        }.map { Set($0.filter { $0.hasSuffix(".autotune.json") }) } : nil
        let sameFiles = names == previous.files
        var result = Snapshot(rules: list.rules, files: names)
        result.entries.reserveCapacity(queries.count)
        var changes: [String: Flags] = [:]
        for query in queries {
            guard !Task.isCancelled else { return nil }
            let entry = previous.entries[query]
            let old = entry?.flags
            // Only installed games can match by files on disk.
            let recommended: Bool
            if !query.installed, sameRules, let old {
                recommended = old.recommended
            } else if !query.installed, added >= 32, let match = index.match(query) {
                recommended = match
            } else {
                recommended = list.match(windowsPath: query.folder, steamAppID: query.appID,
                                         fileExists: { query.installed && GameRecommendations.driveFileExists($0) },
                                         programsIn: query.installed ? GameRecommendations.drivePrograms : nil) != nil
            }
            let tuned: Bool
            let hasFile: Bool
            if let names {
                // Reuse only file membership. Contents can change in place.
                if sameFiles, let entry {
                    hasFile = entry.hasFile
                } else {
                    hasFile = !names.isEmpty && names.contains(GameProfile.stem(query.profile) + ".autotune.json")
                }
                tuned = hasFile && AutoTune.isOn(query.profile) && AutoTune.state(query.profile).status == "found"
            } else {
                // Don't retry an unreadable directory once per game. Recheck on the next refresh.
                hasFile = false
                tuned = AutoTune.enabled && old?.autoTuned == true && AutoTune.isOn(query.profile)
            }
            let flags = Flags(recommended: recommended, autoTuned: tuned)
            result.entries[query] = (flags, hasFile)
            if flags != (old ?? Flags(recommended: false, autoTuned: false)) { changes[query.id] = flags }
        }
        return (result, changes)
    }
}
#endif
