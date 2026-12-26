// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import os
import XCTest
@testable import DeckCore

@MainActor final class DeckFileFilterTests: XCTestCase {
    private func item(_ name: String, inode: UInt64 = 1, folder: Bool = false) throws -> DeckFileItem {
        var status = stat()
        status.st_mode = mode_t(folder ? S_IFDIR : S_IFREG)
        status.st_nlink = 1
        status.st_ino = inode
        return try DeckFileItem(path: DeckFilePath(name), stamp: DeckFileStamp(status))
    }

    private func largeDirectory() throws -> [DeckFileItem] {
        try (0..<256).map { try item("文件\($0).dat") }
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
    }

    private func assertSameStorage(_ lhs: [DeckFileItem], _ rhs: [DeckFileItem]) {
        lhs.withUnsafeBufferPointer { a in
            rhs.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }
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
        _ items: [DeckFileItem], change: (DeckFileFilter, Task<Void, Never>) async throws -> Void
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
        filter.query = "件1"
        let old = Task { await filter.search(); signal.finish() }
        var iterator = started.makeAsyncIterator()
        let ready: Void? = await iterator.next()
        XCTAssertNotNil(ready)
        do {
            defer { resume.signal() }
            try await change(filter, old)
        }
        let expected = filter.rows
        let request = filter.requestID
        await old.value
        if old.isCancelled { XCTAssertEqual(calls.withLock { $0 }, 1) }
        XCTAssertEqual(filter.requestID, request)
        assertSameStorage(filter.rows, expected)
        return filter
    }
}
