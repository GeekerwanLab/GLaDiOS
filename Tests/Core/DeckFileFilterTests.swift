// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import os
import XCTest
@testable import DeckCore

@MainActor final class DeckFileFilterTests: XCTestCase {
    private func item(_ name: String, inode: UInt64 = 1, folder: Bool = false, size: Int64 = 0,
                      seconds: Int = 0, nanos: Int = 0) throws -> DeckFileItem {
        var status = stat()
        status.st_mode = mode_t(folder ? S_IFDIR : S_IFREG)
        status.st_nlink = 1
        status.st_ino = inode
        status.st_size = size
        status.st_mtimespec = timespec(tv_sec: seconds, tv_nsec: nanos)
        return try DeckFileItem(path: DeckFilePath(name), stamp: DeckFileStamp(status))
    }

    private func largeDirectory() throws -> [DeckFileItem] {
        try (0..<256).map { try item("文件\($0).dat") }
    }

    func testFileOrderUsesExactStampsAndKeepsNaturalTiesAndFolders() async throws {
        let filter = DeckFileFilter()
        let items = try [item("Slot2", folder: true), item("Slot10", folder: true),
                         item("Save2", size: .max - 1, seconds: 9, nanos: 1),
                         item("Save3", seconds: 9, nanos: 2),
                         item("Save10", size: .max - 1, seconds: 9, nanos: 1),
                         item("Save11", size: .max, seconds: -1),
                         item("Save20", size: 1, seconds: 10)]
        filter.replace(.init(items))
        assertSameStorage(filter.rows, items)
        filter.order = .newest
        XCTAssertNil(filter.requestID)
        XCTAssertEqual(filter.rows.map(\.name), ["Slot2", "Slot10", "Save20", "Save3", "Save2", "Save10", "Save11"])
        filter.query = "aVe"
        filter.order = .largest
        XCTAssertEqual(filter.query, "aVe")
        XCTAssertEqual(filter.rows.map(\.name), ["Save11", "Save2", "Save10", "Save20", "Save3"])
        filter.query = ""
        XCTAssertEqual(filter.rows.prefix(2).map(\.name), ["Slot2", "Slot10"])
        filter.order = .name
        assertSameStorage(filter.rows, items)
    }

    func testLargeOrderedSnapshotReusedUntilRefreshOrNavigation() async throws {
        let filter = DeckFileFilter()
        var items = try largeDirectory()
        items[22] = try item("文件22.dat", size: 1)
        filter.replace(.init(items))
        filter.order = .largest
        XCTAssertNotNil(filter.requestID)
        XCTAssertTrue(filter.rows.isEmpty)
        await filter.search()
        let ordered = filter.rows
        XCTAssertEqual(ordered.first?.name, "文件22.dat")
        filter.query = "件2"
        await filter.search()
        XCTAssertEqual(filter.rows.first?.name, "文件22.dat")
        filter.query = ""
        XCTAssertNil(filter.requestID)
        assertSameStorage(filter.rows, ordered)
        filter.query = "件2"
        items[23] = try item("文件23.dat", inode: 2, size: 2)
        filter.replace(.init(items))
        await filter.search()
        XCTAssertEqual(filter.rows.first?.stamp.inode, 2)
        XCTAssertEqual(filter.query, "件2")
        let next = try DeckFilePath("目录")
        filter.replace(.init([try item("目录/a"), try item("目录/b", size: 1)], at: next))
        XCTAssertEqual(filter.query, "")
        XCTAssertEqual(filter.order, .largest)
        XCTAssertEqual(filter.rows.map(\.id), ["目录/b", "目录/a"])
        XCTAssertEqual(DeckFileFilter().order, .name)
    }

    func testPendingOrderCannotOverrideNewOrderAndCanRetryAfterDismissal() async throws {
        var items = try largeDirectory()
        items[11] = try item("文件11.dat", seconds: 1)
        items[12] = try item("文件12.dat", size: 1)
        try await withSearchPaused(items, order: .newest) { filter, _ in
            let old = filter.requestID
            filter.order = .largest
            XCTAssertNotEqual(old, filter.requestID)
            await filter.search()
            XCTAssertEqual(filter.rows.first?.name, "文件12.dat")
        }
        let filter = try await withSearchPaused(items, order: .newest) { _, task in task.cancel() }
        XCTAssertTrue(filter.rows.isEmpty)
        await filter.search()
        XCTAssertEqual(filter.rows.first?.name, "文件11.dat")
    }

    func testLocalizedMatchingOrderAndPatchAvailability() async throws {
        let filter = DeckFileFilter()
        let names = ["MOD.xdelta", "ÉTÉ 补丁.exe", "zMoD.zip", "原件.xDeLtA3", "été.exe", "mod A"]
        let items = try names.enumerated().map { try item($1, folder: $0 == 0) }
        for directory in [items, try items + largeDirectory()] {
            filter.replace(.init(directory))
            for text in ["MoD", "e\u{301}té", " ", "补丁", "없음", ""] {
                filter.query = text
                if directory.count == items.count { XCTAssertNil(filter.requestID) }
                await filter.search()
                let expected = directory.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) }
                XCTAssertEqual(filter.rows.map(\.id), expected.map(\.id))
                XCTAssertTrue(filter.snapshot.hasPatch)
            }
        }
        filter.replace(.init([items[0]]))
        XCTAssertFalse(filter.snapshot.hasPatch)
    }

    func testOriginalsExcludePatchesBeforeChoosingSearchThreshold() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("Game/Data")
        try fm.createDirectory(at: folder.appendingPathComponent("Mods.XDELTA"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let root = try DeckFileRoot(base: base, relative: DeckFilePath("Game"), windows: "C:\\Game")
        let path = try DeckFilePath("Data")
        for name in ["A.XDELTA", "B.Xdelta3", "C.vCdIfF", "原件 ÉTÉ.dat"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        for i in 1...127 {
            try Data().write(to: folder.appendingPathComponent("file\(i).dat"))
            guard i >= 126 else { continue }
            let filter = DeckFileFilter()
            let all = try root.list(path).items
            let snapshot = try DeckFileFilter.Snapshot(originalsIn: root, at: path)
            XCTAssertEqual(snapshot.path, path)
            XCTAssertFalse(snapshot.hasPatch)
            XCTAssertEqual(snapshot.items.count, i + 2)
            XCTAssertEqual(snapshot.items.first?.name, "Mods.XDELTA")
            filter.replace(snapshot)
            for query in ["fiLE", "e\u{301}té", "原件", " ", "xdelta", "VCDIFF", ""] {
                filter.query = query
                XCTAssertEqual(filter.requestID != nil, !query.isEmpty && i == 127)
                if filter.requestID != nil { XCTAssertTrue(filter.rows.isEmpty) }
                await filter.search()
                let expected = all.filter { !$0.patch && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
                XCTAssertEqual(filter.rows.map(\.path), expected.map(\.path))
                XCTAssertEqual(filter.rows.map(\.stamp), expected.map(\.stamp))
            }
            assertSameStorage(filter.rows, snapshot.items)
        }
    }

    func testEmptyAndRepeatedReadsReuseStorageWithoutMatchingAgain() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let filter = DeckFileFilter { name, query in
            XCTAssertFalse(Thread.isMainThread)
            calls.withLock { $0 += 1 }
            return name.localizedCaseInsensitiveContains(query)
        }
        let items = try largeDirectory()
        filter.replace(.init(items))
        assertSameStorage(filter.rows, items)
        filter.query = "件1"
        XCTAssertEqual(calls.withLock { $0 }, 0)
        XCTAssertTrue(filter.rows.isEmpty)
        XCTAssertNotNil(filter.requestID)
        await filter.search()
        let results = filter.rows
        XCTAssertFalse(results.isEmpty)
        for _ in 0..<20 {
            filter.query = "件1"
            await filter.search()
            XCTAssertNil(filter.requestID)
            XCTAssertFalse(filter.snapshot.hasPatch)
            assertSameStorage(filter.rows, results)
        }
        filter.query = ""
        assertSameStorage(filter.rows, items)
        XCTAssertEqual(calls.withLock { $0 }, items.count)

        // The panel may disappear before the task for a cached query starts.
        filter.query = "件1"
        let retry = Task { await filter.search() }
        retry.cancel()
        await retry.value
        XCTAssertTrue(filter.rows.isEmpty)
        XCTAssertNotNil(filter.requestID)
        await filter.search()
        assertSameStorage(filter.rows, results)
        XCTAssertEqual(calls.withLock { $0 }, items.count)
    }

    private func assertSameStorage(_ lhs: [DeckFileItem], _ rhs: [DeckFileItem]) {
        lhs.withUnsafeBufferPointer { a in
            rhs.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
    }

    func testBackspaceAndReorderReuseMatchesOnlyUntilRefresh() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let filter = DeckFileFilter { name, query in
            calls.withLock { $0 += 1 }
            return name.localizedCaseInsensitiveContains(query)
        }
        var items = try largeDirectory()
        items[1] = try item("Été1", size: 1, seconds: 4)
        items[2] = try item("Été2", size: 2, seconds: 4)
        items[3] = try item("Été3", size: 2, seconds: 5)
        filter.replace(.init(items))
        let word = "e\u{301}TÉ"
        for query in [word, word + "x", word] {
            filter.query = query
            XCTAssertTrue(filter.rows.isEmpty)
            await filter.search()
        }
        XCTAssertEqual(filter.rows.map(\.name), ["Été1", "Été2", "Été3"])
        filter.order = .largest
        await filter.search()
        XCTAssertEqual(filter.rows.map(\.name), ["Été2", "Été3", "Été1"])
        filter.order = .newest
        await filter.search()
        XCTAssertEqual(filter.rows.map(\.name), ["Été3", "Été1", "Été2"])
        XCTAssertEqual(calls.withLock { $0 }, 2 * items.count)

        items[1] = try item("Été1", inode: 42, seconds: 10)
        filter.replace(.init(items))
        XCTAssertTrue(filter.rows.isEmpty)
        await filter.search()
        XCTAssertEqual(filter.rows.first?.stamp.inode, 42)
        XCTAssertEqual(calls.withLock { $0 }, 3 * items.count)
    }

    func testSearchHistoryIsBoundedByWordsBytesAndRows() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let filter = DeckFileFilter { name, query in
            calls.withLock { $0 += 1 }
            if query.hasPrefix("group") { return name != "Item1024" }
            return name.contains(query)
        }
        let items = try (0..<1_025).map { try item("Item\($0)") }
        filter.replace(.init(items))
        func check(_ query: String, rows: Int = 0, cached: Bool = false) async {
            let before = calls.withLock { $0 }
            filter.query = query
            await filter.search()
            XCTAssertEqual(filter.rows.count, rows)
            XCTAssertEqual(calls.withLock { $0 } - before, cached ? 0 : items.count)
        }
        for i in 0..<8 { await check("absent\(i)") }
        await check("absent0", cached: true)
        await check("absent8")
        await check("absent1")
        await check("absent0", cached: true)
        let long = String(repeating: "x", count: 8_192)
        await check(long)
        await check(long + "y")
        await check(long, cached: true)
        await check(long + "y")
        await check("group1", rows: 1_024)
        await check("group2", rows: 1_024)
        await check("Item", rows: 1_025)
        await check("group1", rows: 1_024, cached: true)
        await check("Item", rows: 1_025)
        await check("group3", rows: 1_024)
        await check("group2", rows: 1_024)
    }

    func testLongUnicodeQueryRunsOffMainEvenForOneFile() async throws {
        let filter = DeckFileFilter { name, query in
            XCTAssertFalse(Thread.isMainThread)
            return name.localizedCaseInsensitiveContains(query)
        }
        let name = String(repeating: "é", count: 120)
        filter.replace(.init([try item(name)]))
        // The decomposed query exceeds the filename byte limit but is a valid match.
        filter.query = String(repeating: "e\u{301}", count: 120)
        XCTAssertNotNil(filter.requestID)
        XCTAssertTrue(filter.rows.isEmpty)
        await filter.search()
        XCTAssertEqual(filter.rows.map(\.name), [name])
        filter.query = String(repeating: "\u{301}", count: 2_048)
        XCTAssertNotNil(filter.requestID)
        await filter.search()
        XCTAssertTrue(filter.rows.isEmpty)
        filter.query = ""
        XCTAssertNil(filter.requestID)
        XCTAssertEqual(filter.rows.map(\.name), [name])
    }

    func testLateSearchCannotReplaceNewInput() async throws {
        let items = try largeDirectory()
        try await withSearchPaused(items) { filter, _ in
            filter.query = "件22"
            await filter.search()
            XCTAssertEqual(filter.rows.first?.name, "文件22.dat")
        }
        try await withSearchPaused(items) { filter, _ in
            let previous = filter.requestID
            filter.query = "件22"
            filter.query = "件1"
            XCTAssertNotEqual(filter.requestID, previous)
            XCTAssertTrue(filter.rows.isEmpty)
        }
    }

    func testRefreshWithSamePathQueryAndRowIDUsesNewStamp() async throws {
        let items = try largeDirectory()
        let filter = try await withSearchPaused(items) { filter, _ in
            let previous = filter.requestID
            var changed = items
            changed[1] = try item("文件1.dat", inode: 2)
            filter.replace(.init(changed))
            XCTAssertEqual(filter.query, "件1")
            XCTAssertNotEqual(filter.requestID, previous)
            XCTAssertTrue(filter.rows.isEmpty)
        }
        await filter.search()
        XCTAssertEqual(filter.rows.first?.stamp.inode, 2)
    }

    func testClearAndNavigationInvalidatePendingSearchImmediately() async throws {
        let items = try largeDirectory()
        try await withSearchPaused(items) { filter, _ in
            filter.query = ""
            XCTAssertNil(filter.requestID)
            assertSameStorage(filter.rows, items)
        }
        try await withSearchPaused(items) { filter, _ in
            let next = try DeckFilePath("目录")
            filter.replace(.init([try item("目录/新文件.dat")], at: next))
            XCTAssertEqual(filter.query, "")
            XCTAssertNil(filter.requestID)
            XCTAssertEqual(filter.rows.map(\.id), ["目录/新文件.dat"])
        }
    }

    func testDismissalCancelsWorkerAndAllowsRetry() async throws {
        let items = try largeDirectory()
        let filter = try await withSearchPaused(items) { _, task in task.cancel() }
        XCTAssertTrue(filter.rows.isEmpty)
        await filter.search()
        XCTAssertEqual(filter.rows.first?.name, "文件1.dat")
    }

    /// Hold the first comparison until the change, independent of scheduler timing.
    @discardableResult
    private func withSearchPaused(
        _ items: [DeckFileItem], order: DeckFileFilter.Order = .name,
        change: (DeckFileFilter, Task<Void, Never>) async throws -> Void
    ) async throws -> DeckFileFilter {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let filter = DeckFileFilter { name, query in
            let first = calls.withLock { $0 += 1; return $0 == 1 }
            if first {
                signal.yield()
                XCTAssertEqual(resume.wait(timeout: .now() + 5), .success)
            }
            return name.localizedCaseInsensitiveContains(query)
        }
        filter.replace(.init(items))
        filter.order = order
        filter.query = "件1"
        let old = Task { await filter.search(); signal.finish() }
        var iterator = started.makeAsyncIterator()
        let ready: Void? = await iterator.next()
        XCTAssertNotNil(ready)
        let beforeResume: Int
        do {
            defer { resume.signal() }
            try await change(filter, old)
            beforeResume = calls.withLock { $0 }
        }
        let expected = filter.rows
        let request = filter.requestID
        await old.value
        // A superseded worker must stop even before the panel cancels its outer task.
        XCTAssertEqual(calls.withLock { $0 }, beforeResume)
        XCTAssertEqual(filter.requestID, request)
        assertSameStorage(filter.rows, expected)
        return filter
    }
}
