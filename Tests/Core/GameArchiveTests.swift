// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
import zlib
@testable import DeckCore

final class GameArchiveTests: XCTestCase {
    private func zip(_ names: [String], symbolic: Bool = false, corrupt: Bool = false) -> Data {
        zip(names.map { ($0, Data("abc".utf8)) }, symbolic: symbolic, corrupt: corrupt)
    }

    /// Raw central-directory entries exercise names and Unix attributes
    /// without relying on an external ZIP tool.
    private func zip(_ entries: [(String, Data)], symbolic: Bool = false, corrupt: Bool = false) -> Data {
        func le(_ n: Int, _ size: Int = 2) -> Data {
            Data((0..<size).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) })
        }
        var local = Data(), central = Data()
        for (name, value) in entries {
            let text = Data(name.utf8)
            let checksum = value.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count)) }
            var common = le(20) + le(0x800) + le(0) + le(0, 4)
            common += le(corrupt ? 1234 : Int(checksum), 4)
            common += le(value.count, 4) + le(value.count, 4) + le(text.count) + le(0)
            central += le(0x02014b50, 4) + le(0x0314) + common + le(0, 6)
            central += le((symbolic ? 0o120777 : 0o100644) << 16, 4) + le(local.count, 4) + text
            local += le(0x04034b50, 4) + common + text + value
        }
        var tail = le(0x06054b50, 4) + le(0, 4) + le(entries.count) + le(entries.count)
        tail += le(central.count, 4) + le(local.count, 4) + le(0)
        return local + central + tail
    }

    private func fixture(_ action: (DeckFileRoot, URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let game = base.appendingPathComponent("game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = try DeckFileRoot(base:base, relative:DeckFilePath("game"), windows:"D:\\game")
        try action(root, game)
    }

    private func extract(_ data: Data, root: DeckFileRoot, game: URL, to folder: DeckFilePath = .root) throws {
        let path = try DeckFilePath("Mods.ZIP")
        try data.write(to: game.appendingPathComponent(path.name), options: .atomic)
        let batch = try DeckFileBatch(root, title:"解压")
        try batch.extract(.init(path:path, stamp:try XCTUnwrap(root.stamp(path))), to:folder)
        try batch.finish().commit(overwrite:false)
    }

    func testUnicodeZipAndUndo() throws {
        try fixture { root, game in
            try extract(zip(["日本語/汉化 & 1.txt","日本語/や.exe"]), root:root, game:game)
            let url = game.appendingPathComponent("日本語/汉化 & 1.txt")
            XCTAssertEqual(try Data(contentsOf:url),Data("abc".utf8))
            XCTAssertEqual(try root.list(DeckFilePath("日本語")).items.count,2)
            try XCTUnwrap(DeckFilePlan.latest(root)).undo()
            XCTAssertNil(try root.stamp(DeckFilePath("日本語")))
        }
    }

    private var samples: [(String, Data)] {
        let block = Data(repeating: 0x81, count: 256 << 10)
        return [("exact.bin", block), ("empty.bin", Data()),
                ("tail.bin", block + Data(repeating: 0xfe, count: block.count) + Data([0, 1, 0xff]))]
    }

    func testArchiveChunkBoundariesAndUndo() throws {
        try fixture { root, game in
            let files = samples.map { ("level/data/" + $0.0, $0.1) } + [("mods.zip", Data([42]))]
            try extract(zip(files), root: root, game: game, to: DeckFilePath("Install"))
            for (name, value) in files {
                XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("Install/" + name)), value, name)
            }
            try XCTUnwrap(DeckFilePlan.latest(root)).undo()
            XCTAssertNil(try root.stamp(DeckFilePath("Install")))
        }
    }

    func testImportAndCopyChunkBoundariesAndUndo() throws {
        try fixture { root, game in
            let files = samples
            let original = Data("save".utf8)
            let save = game.appendingPathComponent("tail.bin")
            try original.write(to: save)
            let batch = try DeckFileBatch(root, title: "导入和复制")
            for (name, value) in files {
                let path = try DeckFilePath("source-" + name)
                let url = game.appendingPathComponent(path.name)
                try value.write(to: url)
                let item = DeckFileItem(path: path, stamp: try XCTUnwrap(root.stamp(path)))
                try batch.add(url, to: .root, name: name)
                try batch.copy(item, to: DeckFilePath("Copies/" + name))
            }
            let plan = try batch.finish()
            XCTAssertEqual(plan.conflicts, ["tail.bin"])
            XCTAssertEqual(try Data(contentsOf: save), original)
            try plan.commit(overwrite: true)
            for (name, value) in files {
                XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent(name)), value, name)
                XCTAssertEqual(try Data(contentsOf: game.appendingPathComponent("Copies/" + name)), value, name)
            }
            try XCTUnwrap(DeckFilePlan.latest(root)).undo()
            XCTAssertEqual(try Data(contentsOf: save), original)
            XCTAssertNil(try root.stamp(DeckFilePath("Copies")))
        }
    }

    func testSharedParentStillChecksDuplicatesAndCombinedLength() throws {
        try fixture { root, game in
            let folder = try DeckFilePath("Install")
            let duplicate = zip(["dir/É.txt", "dir/e\u{301}.TXT"])
            XCTAssertThrowsError(try extract(duplicate, root: root, game: game, to: folder)) {
                XCTAssertEqual($0 as? DeckFileError, .duplicate)
            }
            let parent = String(repeating: String(repeating: "a", count: 240) + "/", count: 3)
            let long = zip([parent + "ok", parent + String(repeating: "b", count: 235)])
            XCTAssertThrowsError(try extract(long, root: root, game: game, to: folder)) {
                XCTAssertEqual($0 as? DeckFileError, .limit)
            }
            XCTAssertNil(try root.stamp(folder))
            XCTAssertNil(try DeckFilePlan.latest(root))
        }
    }

    func testRejectedMembersDoNotPartiallyExtract() throws {
        try fixture { root, game in
            for name in ["../outside","..\\outside","/var/outside","C:\\outside","local/../../outside",
                         ".ideck-changes/1.old","sub/Con","sub/file:stream","a//b","A.TXT","mods.zip"] {
                XCTAssertThrowsError(try extract(zip(["a.txt", name]),root:root,game:game),name)
                XCTAssertEqual(try root.list(.root).items.map(\.name), ["Mods.ZIP"], name)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: game.deletingLastPathComponent().appendingPathComponent("outside").path))
            XCTAssertThrowsError(try extract(zip(["link"],symbolic:true),root:root,game:game))
            XCTAssertThrowsError(try extract(zip(["bad.dat"],corrupt:true),root:root,game:game))
            XCTAssertThrowsError(try extract(Data("PK".utf8),root:root,game:game))
            XCTAssertNil(try DeckFilePlan.latest(root))
        }
    }
}
