// SPDX-License-Identifier: GPL-3.0-only
// GLaDiOS, 2026-12-22. Foundation-only catalog. It never owns artwork or Steam accounts.
import Foundation

enum DeckScope: String, CaseIterable, Sendable {
    case all, installed, pinned, nativeMac, recentlyPlayed, downloading, needsAttention
    var title: String {
        switch self {
        case .all: deckText("全部游戏", "All Games")
        case .installed: deckText("已安装", "Installed")
        case .pinned: deckText("收藏", "Favorites")
        case .nativeMac: deckText("原生Mac游戏", "Native Mac Games")
        case .recentlyPlayed: deckText("最近玩过", "Recently Played")
        case .downloading: deckText("下载中", "Downloading")
        case .needsAttention: deckText("需要处理", "Needs Attention")
        }
    }
}

enum DeckOrder: String, CaseIterable, Sendable {
    case recent, title, hours, added, size
    var title: String {
        switch self {
        case .recent: deckText("最近游玩", "Last Played")
        case .title: deckText("名称", "Name")
        case .hours: deckText("游玩时长", "Play Time")
        case .added: deckText("入库时间", "Date Added")
        case .size: deckText("游戏大小", "Game Size")
        }
    }
}

struct DeckQuery: Equatable, Sendable {
    var text = ""
    var scope: DeckScope = .all {
        didSet {
            if !canFilterInstalled { installedOnly = false }
            if scope != .installed { noPlayHistory = false }
        }
    }
    var order: DeckOrder = .recent
    var source: String?
    var collection: String? {
        // A deleted folder also leaves this scope without selecting a new chip.
        didSet { if !canFilterInstalled { installedOnly = false } }
    }
    var hide32Bit = false
    var installedOnly = false {
        didSet { if !canFilterInstalled { installedOnly = false } }
    }

    var noPlayHistory = false {
        // A delayed controller action must not enable a hidden filter in another scope.
        didSet { if scope != .installed { noPlayHistory = false } }
    }

    var canFilterInstalled: Bool { scope == .pinned || (scope == .all && collection != nil) }
    var hasFilters: Bool { source != nil || hide32Bit || installedOnly || noPlayHistory }
    var isRestricted: Bool { hasFilters || !text.isEmpty || collection != nil || scope != .all }

    mutating func clearFilters() {
        source = nil
        hide32Bit = false
        installedOnly = false
        noPlayHistory = false
    }

    mutating func select(scope: DeckScope) {
        self.scope = scope
        collection = nil
    }

    mutating func select(collection: String) {
        self.collection = collection
        scope = .all
    }

    mutating func show(_ scope: DeckScope = .all) {
        self = DeckQuery(scope:scope,order:order)
    }
}

struct DeckRecord: Equatable, Sendable, Identifiable {
    enum Availability: Equatable, Sendable {
        case cloud, queued, ready, update, damaged
        var installed: Bool { self == .ready || self == .update || self == .damaged }
    }
    let id: String
    var title: String
    var aliases: [String] = []
    var source = "steam"
    var availability: Availability = .cloud
    var played: Date?
    var minutes = 0
    var added: Int?
    var bytes: Int64?
    var is32Bit = false
    var hasMacVersion = false
    var conflict = false
    var isWindowsDesktop = false
}

/// Fold once when a name changes. The query follows the same rules. Separators
/// between aliases prevent a false match spanning the end of one and start of another.
struct DeckName: Sendable {
    private static let locale = Locale(identifier: "zh_Hans_CN")
    let joined: String
    let original: String

    init(_ record: DeckRecord) {
        let names = [record.title] + record.aliases
        original = names.joined(separator: "\u{1f}")
        joined = names.map(Self.fold).joined(separator: "\u{1f}")
    }
    static func fold(_ text: String) -> String {
        // Fold mixed names as a whole so Foundation sees combining marks with their base.
        if text.unicodeScalars.allSatisfy(\.isASCII) {
            let digits = UInt8(ascii: "0")...UInt8(ascii: "9")
            let letters = UInt8(ascii: "a")...UInt8(ascii: "z")
            let bytes = text.lowercased().utf8.filter { digits.contains($0) || letters.contains($0) }
            return String(decoding: bytes, as: UTF8.self)
        }
        let base = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
        return String(base.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
    // Only the index needs canonical bytes. Keep the original string for contains.
    private static func indexKey(_ s: String) -> String {
        if s.utf8.allSatisfy({ $0 < 128 }) { return s }
        var previous: UInt32 = 0
        for scalar in s.unicodeScalars {
            // Foundation can leave a Hangul syllable and its trailing jamo separate.
            if (0x11A8...0x11C2).contains(scalar.value), (0xAC00...0xD7A3).contains(previous) {
                return s.decomposedStringWithCanonicalMapping.precomposedStringWithCanonicalMapping
            }
            previous = scalar.value
        }
        return s.precomposedStringWithCanonicalMapping
    }

    // A two-byte inverted index only chooses the shortest candidate list.
    // Exact, normalized substring checks below handle collisions, Han text,
    // and multiple aliases. The separator is never part of the user's search.
    static func grams(_ s: String, _ visit: (UInt16) -> Void) {
        var last: UInt16?
        for byte in indexKey(s).utf8 {
            if byte == 31 { last = nil; continue }
            if let previous = last { visit((previous << 8) | UInt16(byte)) }
            last = UInt16(byte)
        }
    }

    fileprivate var uniqueGrams: Set<UInt16> {
        var result = Set<UInt16>()
        Self.grams(joined) { result.insert($0) }
        return result
    }
}

struct DeckCatalog: Sendable {
    private(set) var records: [DeckRecord] = []
    private(set) var indexByID: [String: Int] = [:]
    private var names: [DeckName] = []
    private var postings: [UInt16: [Int32]] = [:]
    private var sorted: [DeckOrder: (indices: [Int], canFilter: Bool)] = [:]
    private var titleRank: [Int] = []
    private(set) var sources: [String] = []
    private(set) var installed = 0
    private(set) var needsAttention = 0
    private(set) var nameBuilds = 0
    private(set) var revision: UInt64 = 0
    private(set) var indexBuilds = 0
    private(set) var titleBuilds = 0

    subscript(id: String) -> DeckRecord? {
        indexByID[id].map { records[$0] }
    }

    // String equality ignores canonical spelling. Keep the original bytes
    // for display and localized ordering even if the search keys match.
    static func sameSpelling(_ lhs: String, _ rhs: String) -> Bool {
        let match = lhs.utf8.withContiguousStorageIfAvailable { a in
            rhs.utf8.withContiguousStorageIfAvailable { b in
                guard a.count == b.count else { return false }
                guard let x = a.baseAddress, let y = b.baseAddress else { return a.isEmpty }
                return x == y || memcmp(x, y, a.count) == 0
            }
        }
        return match.flatMap { $0 } ?? lhs.utf8.elementsEqual(rhs.utf8)
    }

    // Keep the constant-time path for shared snapshots and alias arrays.
    private static func sharesStorage<T>(_ lhs: [T], _ rhs: [T]) -> Bool {
        lhs.count == rhs.count && lhs.withUnsafeBufferPointer { a in
            rhs.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
    }

    static func sameAliases(_ lhs: [String], _ rhs: [String]) -> Bool {
        sharesStorage(lhs, rhs) || lhs.elementsEqual(rhs, by: sameSpelling)
    }

    /// Publication is all-or-nothing, even if a store removed titles mid-refresh.
    /// Percentage ticks that don't change availability never invalidate this catalog.
    @discardableResult
    mutating func update(_ incoming: [DeckRecord]) -> Bool {
        guard !Self.sharesStorage(incoming, records) else { return false }
        // If every ID is still at the same offset, the input is already
        // unique and nonempty by construction. Reuse the map and names.
        let moved = incoming.count != records.count ||
            incoming.indices.contains { incoming[$0].id != records[$0].id }
        var refreshSources = moved
        var refreshCounts = moved
        var changedSorts = Set<DeckOrder>()
        var changedNames: [Int] = []
        var titleChanged = false
        var nextNames: [DeckName]
        if moved {
            var namesChanged = false
            var next: [DeckRecord] = []
            var nextMap: [String:Int] = [:]
            nextNames = []
            next.reserveCapacity(incoming.count)
            nextMap.reserveCapacity(incoming.count)
            nextNames.reserveCapacity(incoming.count)
            for row in incoming where !row.id.isEmpty && nextMap[row.id] == nil {
                nextMap[row.id] = next.count
                next.append(row)
                if let old = indexByID[row.id], Self.sameSpelling(records[old].title, row.title),
                   Self.sameAliases(records[old].aliases, row.aliases) {
                    nextNames.append(names[old])
                } else {
                    nextNames.append(DeckName(row))
                    namesChanged = true
                    nameBuilds += 1
                }
            }
            guard namesChanged || next != records else { return false }
            records = next
            indexByID = nextMap
        } else {
            var filtersChanged = false
            nextNames = names
            for i in incoming.indices {
                let row = incoming[i], prior = records[i]
                let sameTitle = Self.sameSpelling(prior.title, row.title)
                if !sameTitle || !Self.sameAliases(prior.aliases, row.aliases) {
                    nextNames[i] = DeckName(row)
                    if !sameTitle { titleChanged = true }
                    changedNames.append(i)
                    nameBuilds += 1
                }
                if row.played != prior.played || row.availability.installed != prior.availability.installed {
                    changedSorts.insert(.recent)
                }
                if row.is32Bit != prior.is32Bit || row.hasMacVersion != prior.hasMacVersion ||
                    row.isWindowsDesktop != prior.isWindowsDesktop { filtersChanged = true }
                if row.source != prior.source { refreshSources = true }
                if row.conflict != prior.conflict || row.availability != prior.availability { refreshCounts = true }
                if row.bytes != prior.bytes { changedSorts.insert(.size) }
                if row.added != prior.added { changedSorts.insert(.added) }
                if row.minutes != prior.minutes { changedSorts.insert(.hours) }
            }
            guard filtersChanged || refreshSources || refreshCounts ||
                    !changedNames.isEmpty || !changedSorts.isEmpty else { return false }
            records = incoming
        }
        // Posting lists use row offsets. Patch small edits in place, but avoid
        // repeatedly shifting long lists when a whole batch of names changes.
        if moved || changedNames.count > 16 {
            postings.removeAll(keepingCapacity: true)
            for (index, name) in nextNames.enumerated() {
                let tag = Int32(index)
                DeckName.grams(name.joined) { gram in
                    if postings[gram]?.last != tag { postings[gram, default: []].append(tag) }
                }
            }
            indexBuilds += 1
        } else {
            for i in changedNames { updatePostings(at: i, to: nextNames[i]) }
        }
        names = nextNames
        if moved || titleChanged {
            let order = records.indices.sorted {
                let cmp = records[$0].title.localizedStandardCompare(records[$1].title)
                return cmp == .orderedSame ? records[$0].id < records[$1].id : cmp == .orderedAscending
            }
            sorted = [.title: (order, true)]
            titleRank = Array(repeating: 0, count: records.count)
            for (rank,i) in order.enumerated() { titleRank[i] = rank }
            titleBuilds += 1
        } else {
            for key in changedSorts { sorted[key] = nil }
        }
        if refreshSources { sources = Set(records.map(\.source)).sorted() }
        if refreshCounts {
            installed = records.lazy.filter(\.availability.installed).count
            needsAttention = records.lazy.filter { $0.conflict || $0.availability == .damaged || $0.availability == .update }.count
        }
        revision &+= 1
        return true
    }

    private mutating func updatePostings(at index: Int, to name: DeckName) {
        // A gram can occur in both the title and several aliases of this row.
        let old = names[index].uniqueGrams
        let new = name.uniqueGrams
        let tag = Int32(index)
        for gram in old where !new.contains(gram) {
            postings[gram]?.removeAll { $0 == tag }
            if postings[gram]?.isEmpty == true { postings[gram] = nil }
        }
        for gram in new where !old.contains(gram) {
            if let offset = postings[gram]?.firstIndex(where: { $0 > tag }) {
                postings[gram]?.insert(tag, at: offset)
            } else {
                postings[gram, default: []].append(tag)
            }
        }
    }

    // Both full orders and search hits use this hot loop. Capture the two
    // buffers once and read only the sort keys, not whole rows with aliases.
    private func sort(_ indices: inout [Int], by key: DeckOrder) {
        indices.sort { [records, titleRank] i, j in
            switch key {
            case .recent:
                let a = records[i].played, b = records[j].played
                if a != b { return (a ?? .distantPast) > (b ?? .distantPast) }
                let lhs = records[i].availability.installed, rhs = records[j].availability.installed
                if lhs != rhs { return lhs }
            case .size:
                let a = records[i].bytes, b = records[j].bytes
                if a != b { return (a ?? -1) > (b ?? -1) }
            case .hours:
                let a = records[i].minutes, b = records[j].minutes
                if a != b { return a > b }
            case .added:
                let a = records[i].added, b = records[j].added
                if a != b { return (a ?? Int.min) > (b ?? Int.min) }
            case .title: break
            }
            return titleRank[i] < titleRank[j]
        }
    }

    // The full recent order is also used to populate the home shelves.
    // Sort only the dated rows. Each undated group already has its exact
    // tie-break order in the title index, including IDs for equal titles.
    private func recentIndices(inTitleOrder titles: [Int]) -> [Int]? {
        // Count during the sentinel check. With mostly dated games the
        // smaller sort can cost more than the original, plus two extra scans.
        var dated = 0
        for i in records.indices {
            guard let date = records[i].played else { continue }
            guard date > .distantPast else { return nil }
            dated += 1
        }
        if dated > records.count / 2 {
            var all = Array(records.indices)
            sort(&all, by: .recent)
            return all
        }
        var indices: [Int] = []
        indices.reserveCapacity(records.count)
        if dated > 0 {
            for i in records.indices where records[i].played != nil { indices.append(i) }
            sort(&indices, by: .recent)
        }
        for installed in [true, false] {
            for i in titles where records[i].played == nil && records[i].availability.installed == installed {
                indices.append(i)
            }
        }
        return indices
    }

    private mutating func sortedIndices(by key: DeckOrder) -> [Int] {
        if let ready = sorted[key] { return ready.indices }
        if key == .recent, let titles = sorted[.title]?.indices,
           let indices = recentIndices(inTitleOrder: titles) {
            sorted[key] = (indices, true)
            return indices
        }
        var indices = Array(records.indices)
        sort(&indices, by: key)
        // When a real value equals the fallback for nil, the comparison can skip
        // the title tie-break. Sorting a subset then differs from filtering.
        let canFilter = switch key {
        case .recent: !records.contains { $0.played == .distantPast || $0.played?.timeIntervalSinceReferenceDate.isNaN == true }
        case .size: !records.contains { $0.bytes == -1 }
        case .added: !records.contains { $0.added == .min }
        case .hours, .title: true
        }
        sorted[key] = (indices, canFilter)
        return indices
    }

    private func candidates(_ pieces: inout [String]) -> [Int32]? {
        var shortest: [Int32]?
        var first = 0
        for (index, piece) in pieces.enumerated() {
            DeckName.grams(piece) { gram in
                let list = postings[gram] ?? []
                if list.count < (shortest?.count ?? .max) {
                    shortest = list
                    first = index
                }
            }
            if shortest?.isEmpty == true { break }
        }
        // Check the most selective term first. A common prefix otherwise
        // costs a full substring check on every candidate for a rarer term.
        if first != 0 { pieces.swapAt(0, first) }
        return shortest
    }

    mutating func results(_ query: DeckQuery, pinned: Set<String> = [], memberIDs: Set<String>? = nil, limit: Int? = nil) -> [String] {
        let maxCount = max(0, limit ?? records.count)
        guard maxCount > 0 else { return [] }
        let raw = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = raw.split(whereSeparator: \.isWhitespace).map { DeckName.fold(String($0)) }.filter { !$0.isEmpty }
        let candidates = candidates(&parts)
        // Matching games tie on both play fields. Reuse the title order even
        // when an excluded game's date collides with the missing-date sentinel.
        let history = query.scope == .installed && query.noPlayHistory
        let sortKey: DeckOrder = history && (query.order == .recent || query.order == .hours) ? .title : query.order
        let order: [Int]
        let needsSort: Bool
        var included: [Bool] = []
        if let candidates, candidates.count <= records.count / 2 || sorted[sortKey]?.canFilter != true {
            order = candidates.map(Int.init)
            needsSort = true
        } else {
            // Broad searches can walk the cached order and stop at the limit.
            // Keep the gram prefilter for lists that omit some rows.
            if let candidates, candidates.count < records.count {
                included = Array(repeating: false, count: records.count)
                for i in candidates { included[Int(i)] = true }
            }
            order = sortedIndices(by: sortKey)
            needsSort = false
        }
        let installedOnly = query.scope == .installed || (query.canFilterInstalled && query.installedOnly)
        var hits: [Int] = []
        hits.reserveCapacity(min(maxCount, order.count))
        for i in order {
            if !included.isEmpty && !included[i] { continue }
            let row = records[i]
            if let source = query.source, source != row.source { continue }
            if let ids = memberIDs, !ids.contains(row.id) { continue }
            if query.hide32Bit && row.is32Bit { continue }
            if installedOnly && !row.availability.installed { continue }
            // Local games may have only a date. Steam may supply only minutes.
            if history && (row.isWindowsDesktop || row.played != nil || row.minutes != 0) { continue }
            switch query.scope {
            case .all, .installed: break
            case .recentlyPlayed: if row.played == nil { continue }
            case .pinned: if !pinned.contains(row.id) { continue }
            case .nativeMac: if !row.hasMacVersion { continue }
            case .downloading: if row.availability != .queued { continue }
            case .needsAttention: if !row.conflict && row.availability != .damaged && row.availability != .update { continue }
            }
            if !raw.isEmpty {
                if parts.isEmpty {
                    if !names[i].original.localizedCaseInsensitiveContains(raw) { continue }
                } else if !parts.allSatisfy({ names[i].joined.contains($0) }) { continue }
            }
            hits.append(i)
            if !needsSort && hits.count == maxCount { break }
        }
        if needsSort { sort(&hits, by: sortKey) }
        return hits.prefix(maxCount).map { records[$0].id }
    }
}
