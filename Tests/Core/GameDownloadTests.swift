// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import DeckCore

final class GameDownloadTests: XCTestCase {
    func testRedirectAndNamePolicy() throws {
        let release = try DeckPatchURL.parse(" https://example.org/release/示例包.7z\n")
        let cdn = try DeckPatchURL.parse("https://assets.example.org/p?token=temporary")
        let insecure = try DeckPatchURL.parse("http://example.org/download")
        XCTAssertTrue(DeckPatchURL.redirect(from:release,to:cdn))
        XCTAssertTrue(DeckPatchURL.redirect(from:insecure,to:cdn))
        XCTAssertFalse(DeckPatchURL.redirect(from:release,to:insecure))
        XCTAssertFalse(DeckPatchURL.redirect(from:cdn,to:nil))
        for invalid in ["file:///tmp/a","data:text/plain,exe","javascript:a","https://u:p@example.org",
                        "https://", "//example.org/path", "https://h/a\r\nX:1", "https://h\\share\\x"] {
            XCTAssertThrowsError(try DeckPatchURL.parse(invalid), invalid)
        }
        XCTAssertEqual(DeckPatchURL.name("../other",original:release),"示例包.7z")
        XCTAssertEqual(DeckPatchURL.name("A & B.exe",original:release),"A & B.exe")
        XCTAssertEqual(DeckPatchURL.name("NUL",original:release),"示例包.7z")
    }

    func testDownloadIsOnlySavedWhenExplicitlyStaged() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let game = base.appendingPathComponent("game")
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = try DeckFileRoot(base:base,relative:DeckFilePath("game"),windows:"C:\\game")
        let source = base.appendingPathComponent("transfer")
        try Data("abc".utf8).write(to: source)
        var file = try DeckDownloadedFile(temporary:source,name:"补丁.zip",canceled:{ false }) as DeckDownloadedFile?
        let path = try XCTUnwrap(file?.url)
        XCTAssertEqual(file?.sha256,"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertTrue(try root.list(.root).items.isEmpty)
        let batch = try DeckFileBatch(root,title:"保存下载")
        try file?.stage(batch,into:DeckFilePath("补丁"),as:"A & B.zip")
        try batch.finish().commit(overwrite:false)
        XCTAssertEqual(try Data(contentsOf:game.appendingPathComponent("补丁/A & B.zip")),Data("abc".utf8))
        try Data("altered".utf8).write(to:path)
        XCTAssertThrowsError(try file!.stage(DeckFileBatch(root,title:"保存"),into:.root,as:"update.zip"))
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        try Data("abc".utf8).write(to: source)
        XCTAssertThrowsError(try DeckDownloadedFile(temporary:source,name:"a",canceled:{ true }))
    }

    func testPartialResponsesNeedTheWholeFile() throws {
        let url = try DeckPatchURL.parse("https://example.org/patch.7z")
        func check(_ status: Int, _ headers: [String: String], _ bytes: Int64) throws {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                         headerFields: headers))
            try DeckPatchURL.validate(response, bytes: bytes)
        }
        try check(200, [:], 120)
        try check(206, ["Content-Range": "bytes 60-119/120"], 120)
        XCTAssertThrowsError(try check(200, ["Content-Length": "120"], 60))
        XCTAssertThrowsError(try check(206, ["Content-Range": "bytes 60-119/120"], 60))
        XCTAssertThrowsError(try check(206, ["Content-Range": "bytes 0-59/120"], 60))
        XCTAssertThrowsError(try check(206, [:], 120))
        XCTAssertThrowsError(try check(200, [:], 0))
        XCTAssertThrowsError(try check(200, [:], Int64.max))
    }
}
