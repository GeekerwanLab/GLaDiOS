// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import DeckCore

final class FileHashIOTests: XCTestCase {
    private let fm = FileManager.default
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var source: URL { base.appendingPathComponent("source.bin") }
    private let chunk = 256 << 10

    override func setUpWithError() throws {
        try fm.createDirectory(at: base.appendingPathComponent("files"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func root() throws -> DeckFileRoot {
        try DeckFileRoot(base: base, relative: DeckFilePath("files"), windows: "C:\\files")
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func testRootHashAtChunkBoundaries() throws {
        let root = try root()
        let path = try DeckFilePath("input.bin")
        for size in [0, chunk - 1, chunk, chunk + 1] {
            let data = Data(repeating: 0x52, count: size)
            try data.write(to: root.url.appendingPathComponent(path.name))
            let item = DeckFileItem(path: path, stamp: try XCTUnwrap(root.stamp(path)))
            XCTAssertEqual(try root.sha256(item), digest(data))
        }
    }

    func testDownloadAndStagePartialLastChunkThenUndo() throws {
        let root = try root()
        let data = Data(repeating: 1, count: chunk) + Data(repeating: 2, count: chunk) + Data([3, 4, 5])
        try data.write(to: source)
        let file = try DeckDownloadedFile(temporary: source, name: "patch.bin", canceled: { false })
        XCTAssertEqual(file.sha256, digest(data))
        let destination = root.url.appendingPathComponent(file.name)
        let original = Data("original".utf8)
        try original.write(to: destination)
        let batch = try DeckFileBatch(root, title: "Save")
        try file.stage(batch, into: .root, as: file.name)
        XCTAssertEqual(try Data(contentsOf: destination), original)
        try batch.finish().commit(overwrite: true)
        XCTAssertEqual(try Data(contentsOf: destination), data)
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }

    func testCancelOnSecondChunkRemovesMovedFile() throws {
        try Data(repeating: 1, count: chunk * 3).write(to: source)
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        var checks = 0
        XCTAssertThrowsError(try DeckDownloadedFile(temporary: source, name: "patch.bin") {
            checks += 1
            return checks == 2
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 2)
        // The descriptor follows the moved file without enumerating the shared temporary directory.
        var info = stat()
        XCTAssertEqual(fstat(handle.fileDescriptor, &info), 0)
        XCTAssertEqual(info.st_nlink, 0)
    }

    func testStageRechecksDigestEvenWhenStampMatches() throws {
        let root = try root()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try Data(repeating: 1, count: chunk + 1).write(to: source)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        let file = try DeckDownloadedFile(temporary: source, name: "patch.bin", canceled: { false })
        let handle = try FileHandle(forWritingTo: file.url)
        try handle.seek(toOffset: UInt64(chunk))
        try handle.write(contentsOf: Data([2]))
        try handle.close()
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.url.path)
        let input = try FileHandle(forReadingFrom: file.url)
        defer { try? input.close() }
        XCTAssertEqual(try DeckFileStamp.read(input.fileDescriptor), file.identity)
        let batch = try DeckFileBatch(root, title: "Save")
        XCTAssertThrowsError(try file.stage(batch, into: .root, as: file.name)) {
            XCTAssertEqual($0 as? DeckFileError, .changed)
        }
        XCTAssertThrowsError(try batch.finish())
        XCTAssertNil(try root.stamp(DeckFilePath(file.name)))
    }

    func testReadFailureIsNotEndOfFile() throws {
        try Data().write(to: source)
        let handle = try FileHandle(forWritingTo: source)
        defer { try? handle.close() }
        XCTAssertThrowsError(try DeckFileRoot.forEachChunk(of: handle, sizeHint: 0) { _ in XCTFail("Unexpected bytes") }) {
            XCTAssertEqual($0 as? DeckFileError, .storage)
        }
    }
}
