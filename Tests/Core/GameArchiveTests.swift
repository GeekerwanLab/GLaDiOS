// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import DeckCore

final class GameArchiveTests: XCTestCase {
    /// Tiny stored ZIP. Using raw central-directory entries lets the tests
    /// exercise hostile names and Unix attributes without an external tool.
    private func zip(_ names: [String], symbolic: Bool = false, corrupt: Bool = false) -> Data {
        func le(_ n: Int, _ size: Int = 2) -> Data {
            Data((0..<size).map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) })
        }
        let value = Data("abc".utf8)
        var local = Data(), central = Data()
        for name in names {
            let text = Data(name.utf8)
            var common = le(20) + le(0x800) + le(0) + le(0, 4)
            common += le(corrupt ? 1234 : 0x352441c2, 4)
            common += le(value.count, 4) + le(value.count, 4) + le(text.count) + le(0)
            central += le(0x02014b50, 4) + le(0x0314) + common + le(0, 6)
            central += le((symbolic ? 0o120777 : 0o100644) << 16, 4) + le(local.count, 4) + text
            local += le(0x04034b50, 4) + common + text + value
        }
        var tail = le(0x06054b50, 4) + le(0, 4) + le(names.count) + le(names.count)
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

    private func extract(_ data: Data, root: DeckFileRoot, game: URL) throws {
        let path = try DeckFilePath("Mods.ZIP")
        try data.write(to: game.appendingPathComponent(path.name), options: .atomic)
        let batch = try DeckFileBatch(root, title:"解压")
        try batch.extract(.init(path:path, stamp:try XCTUnwrap(root.stamp(path))), to:.root)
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
