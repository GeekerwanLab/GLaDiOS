// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
import CryptoKit
@testable import DeckCore

final class GameDeltaTests: XCTestCase {
    let fm = FileManager.default
    var home: URL!
    var game: URL!
    var root: DeckFileRoot!
    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = home.appendingPathComponent("Game")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        root = try .init(base: home, relative: DeckFilePath("Game"), windows:"C:\\Game")
    }
    override func tearDownWithError() throws { try fm.removeItem(at: home) }

    @discardableResult func write(_ path: String, _ data: Data) throws -> DeckFileItem {
        let file = game.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        let name = try DeckFilePath(path)
        return .init(path:name, stamp:try XCTUnwrap(root.stamp(name)))
    }

    func read(_ path: String) throws -> Data { try Data(contentsOf: game.appendingPathComponent(path)) }
    func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format:"%02x",$0) }.joined() }
    func encode(_ n: Int) -> Data {
        if n < 128 { return Data([UInt8(n)]) }
        var bytes: [UInt8] = [UInt8(n & 127)]
        var value = n >> 7
        while value != 0 { bytes.append(UInt8(value & 127) | 128); value >>= 7 }
        return Data(bytes.reversed())
    }

    func header(_ before: String, _ after: String) -> Data {
        let path = Data("other\\result.dat#\(digest(after))//..\\..\\source.dat#\(digest(before))/".utf8)
        return Data([0xd6,0xc3,0xc4,0,4]) + encode(path.count) + path
    }

    /// Adds, single/double instructions, source and overlapping target COPY.
    func fixture(_ old: String, _ new: String, invalid: Bool = false) -> Data {
        let output = invalid ? "unexpected" : new
        let text = Data(new.utf8)
        let body = Data([UInt8(text.count),0,UInt8(text.count),2,0]) + text + Data([1,UInt8(text.count)])
        return header(old,output) + Data([0,UInt8(body.count)]) + body
    }

    func testMatchAssetBatchAndRestore() throws {
        let folder = try DeckFilePath("patch")
        try write("source.dat",Data("main".utf8))
        try write("二/source.dat",Data("two".utf8))
        try write("patch/01.xdelta",fixture("main","patched"))
        try write("patch/02.vcdiff",fixture("two","second"))
        try write("patch/二/lang/strings.json",Data("translation".utf8))
        try write("patch/setup.exe",Data("skip".utf8))
        try write("patch/saves/slot",Data("skip".utf8))
        var plan = try DeckDeltaPackage.scan(root,folder:folder)
        XCTAssertTrue(plan.ready)
        XCTAssertEqual(plan.mappings.compactMap { $0.target?.id },["source.dat","二/source.dat"])
        XCTAssertEqual(plan.assets.map(\.destination.string),["二/lang/strings.json"])
        XCTAssertEqual(plan.ignored,2)
        XCTAssertFalse(plan.includeAssets)
        plan.includeAssets = true
        let batch = try DeckFileBatch(root,title:"apply")
        try plan.apply(to:batch)
        XCTAssertEqual(try read("source.dat"), Data("main".utf8))
        let staged = try batch.finish()
        XCTAssertThrowsError(try staged.commit(overwrite:false))
        try staged.commit(overwrite:true)
        XCTAssertEqual(try read("source.dat"), Data("patched".utf8))
        XCTAssertEqual(try read("二/source.dat"), Data("second".utf8))
        XCTAssertEqual(try read("二/lang/strings.json"), Data("translation".utf8))
        XCTAssertNil(try root.stamp(DeckFilePath("setup.exe")))
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        XCTAssertEqual(try read("source.dat"), Data("main".utf8))
        XCTAssertEqual(try read("二/source.dat"), Data("two".utf8))
        XCTAssertNil(try root.stamp(DeckFilePath("二/lang")))
    }

    func testRepeatedPatchTargetLeavesBatchEmpty() throws {
        let source = try write("source.dat", Data("main".utf8))
        try write("patch/01.xdelta", fixture("main", "first"))
        try write("patch/02.xdelta", fixture("main", "second"))
        var plan = try DeckDeltaPackage.scan(root, folder: DeckFilePath("patch"))
        XCTAssertTrue(plan.ready)
        XCTAssertEqual(plan.mappings.compactMap { $0.target?.id }, [source.id, source.id])

        let batch = try DeckFileBatch(root, title: "apply")
        XCTAssertThrowsError(try plan.apply(to: batch)) {
            XCTAssertEqual($0 as? DeckFileError, .duplicate)
        }
        plan.mappings.removeLast()
        try plan.apply(to: batch)
        XCTAssertEqual(try batch.finish().count, 1)
    }

    func testAssetOverlappingPatchTargetOnlyConflictsWhenSelected() throws {
        try write("source.dat", Data("main".utf8))
        try write("patch/01.xdelta", fixture("main", "patched"))
        try write("patch/SOURCE.DAT", Data("addon".utf8))
        try assertAssetConflictThenRetry(targets: ["source.dat"])
    }

    func testPatchTargetCannotBeAnAncestorOfASelectedAsset() throws {
        try write("source.dat", Data("main".utf8))
        try write("patch/01.xdelta", fixture("main", "patched"))
        try write("patch/SOURCE.DAT/lang/fr.txt", Data("addon".utf8))
        try assertAssetConflictThenRetry(targets: ["source.dat"])
    }

    func testSelectedAssetCannotBeAParentOfAPatchTarget() throws {
        try write("source.dat", Data("main".utf8))
        try write("one/source.dat", Data("two".utf8))
        try write("patch/01.xdelta", fixture("main", "first"))
        try write("patch/02.xdelta", fixture("two", "second"))
        try write("patch/ONE", Data("addon".utf8))
        try assertAssetConflictThenRetry(targets: ["source.dat", "one/source.dat"])
    }

    func testSharedParentsAndSameNamesInDifferentFoldersAreAllowed() throws {
        try write("one/source.dat", Data("main".utf8))
        try write("two/source.dat", Data("two".utf8))
        try write("patch/01.xdelta", fixture("main", "first"))
        try write("patch/02.xdelta", fixture("two", "second"))
        try write("patch/one/source.dat.fr", Data("a".utf8))
        try write("patch/two/source.dat.fr", Data("b".utf8))
        var plan = try DeckDeltaPackage.scan(root, folder: DeckFilePath("patch"))
        plan.includeAssets = true
        let batch = try DeckFileBatch(root, title: "apply")
        try plan.apply(to: batch)
        try batch.finish().commit(overwrite: true)
        XCTAssertEqual(try read("one/source.dat"), Data("first".utf8))
        XCTAssertEqual(try read("two/source.dat"), Data("second".utf8))
        XCTAssertEqual(try read("one/source.dat.fr"), Data("a".utf8))
        XCTAssertEqual(try read("two/source.dat.fr"), Data("b".utf8))
    }

    private func assertAssetConflictThenRetry(targets: [String]) throws {
        var plan = try DeckDeltaPackage.scan(root, folder: DeckFilePath("patch"))
        plan.includeAssets = true
        XCTAssertTrue(plan.ready)
        XCTAssertEqual(plan.mappings.compactMap { $0.target?.id }, targets)

        let batch = try DeckFileBatch(root, title: "apply")
        XCTAssertThrowsError(try plan.apply(to: batch)) {
            XCTAssertEqual($0 as? DeckFileError, .duplicate)
        }
        XCTAssertThrowsError(try batch.finish())
        plan.includeAssets = false
        try plan.apply(to: batch)
        XCTAssertEqual(try batch.finish().count, targets.count)
    }

    func testSingleRequiresTheSelectedPatchInTheSameFolder() throws {
        let patch = try write("one/中文.XDELTA", fixture("before", "after"))
        let folder = try DeckFilePath("one")
        let wrongCase = DeckFileItem(path: try DeckFilePath("one/中文.xdelta"), stamp: patch.stamp)
        let notPatch = try write("one/other.dat", fixture("before", "after"))
        XCTAssertThrowsError(try DeckDeltaPackage.scan(root, folder: .root, single: patch))
        XCTAssertThrowsError(try DeckDeltaPackage.scan(root, folder: folder, single: wrongCase))
        XCTAssertThrowsError(try DeckDeltaPackage.scan(root, folder: folder, single: notPatch))
        let replacement = try write(patch.id, fixture("before", "updated"))
        XCTAssertThrowsError(try DeckDeltaPackage.scan(root, folder: folder, single: patch)) {
            XCTAssertEqual($0 as? DeckFileError, .changed)
        }
        try fm.removeItem(at: game.appendingPathComponent(patch.id))
        XCTAssertThrowsError(try DeckDeltaPackage.scan(root, folder: folder, single: replacement))
    }

    func testSingleMatchesFoldedNameButNeverPicksAnAmbiguousCopy() throws {
        let source = try write("Écran.dat", Data("before".utf8))
        let fields = Data("out//e\u{301}CRAN.DAT#\(digest("before"))/".utf8)
        let patch = try write("中文.XDELTA", Data([0xd6,0xc3,0xc4,0,4]) + encode(fields.count) + fields)
        try write("broken.vcdiff", Data())
        try fm.createSymbolicLink(at: game.appendingPathComponent("link"), withDestinationURL: home)
        let plan = try DeckDeltaPackage.scan(root, folder: .root, single: patch)
        XCTAssertEqual(plan.mappings.map(\.id), [patch.id])
        XCTAssertEqual(plan.mappings.first?.target?.id, source.id)
        XCTAssertEqual(plan.ignored, 1)
        XCTAssertTrue(plan.assets.isEmpty)

        try write("other/écran.dat", Data("before".utf8))
        XCTAssertFalse(try DeckDeltaPackage.scan(root, folder: .root, single: patch).ready)
    }

    func testSingleSkipsPatchTreeAndNestedInstallation() throws {
        let target = try write("source.dat", Data("before".utf8))
        let patch = try write("Patch/one.xdelta", fixture("before", "after"))
        try write("Patch/source.dat", Data("before".utf8))
        try write("Other/Game/SOURCE.DAT", Data("before".utf8))
        let guarded = try DeckFileRoot(base: home, relative: DeckFilePath("Game"), windows: root.windows,
                                       excluded: [DeckFilePath("other/game")])
        let plan = try DeckDeltaPackage.scan(guarded, folder: patch.path.parent, single: patch)
        XCTAssertEqual(plan.mappings.first?.target?.id, target.id)
        XCTAssertTrue(plan.assets.isEmpty)
    }

    func testIncompleteSearchCannotClaimAUniqueMatch() throws {
        let folder = try DeckFilePath("patch")
        try write("patch/diff.xdelta", fixture("one", "patched"))
        for i in 0..<256 {
            try write("part-\(i)/source.dat", Data((i == 0 ? "one" : "different").utf8))
        }
        XCTAssertTrue(try DeckDeltaPackage.scan(root, folder: folder).ready)
        try write("part-256/source.dat", Data("different".utf8))
        let plan = try DeckDeltaPackage.scan(root, folder: folder)
        XCTAssertFalse(plan.ready)
        XCTAssertNil(plan.mappings.first?.target)
    }

    func testWrongSourceAmbiguousMatchAndFailedBatchKeepOriginals() throws {
        let correct = try write("source.dat",Data("one".utf8))
        let wrong = try write("chapter/source.dat",Data("two".utf8))
        try write("backup/source.dat",Data("one".utf8))
        let folder = try DeckFilePath("patch")
        try write("patch/01.xdelta",fixture("one","first"))
        try write("patch/02.xdelta",fixture("two","second",invalid:true))
        var plan = try DeckDeltaPackage.scan(root,folder:folder)
        XCTAssertFalse(plan.ready)
        XCTAssertNil(plan.mappings[0].target)
        plan.mappings[0].target = wrong
        XCTAssertThrowsError(try plan.apply(to:DeckFileBatch(root,title:"bad input")))
        plan.mappings[0].target = correct
        XCTAssertTrue(plan.ready)
        XCTAssertThrowsError(try plan.apply(to:DeckFileBatch(root,title:"bad output")))
        XCTAssertEqual(try read("source.dat"),Data("one".utf8))
        XCTAssertEqual(try read("chapter/source.dat"),Data("two".utf8))
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testOverlappingTargetAndPreviousWindow() throws {
        let source = try write("source.dat",Data("01234567".utf8))
        // ADD 'X', COPY 4 bytes from source using SELF, COPY last four six
        // times using HERE, RUN '!', then use VCD_TARGET in a second window.
        let full = "X2345234523452345234523452345!!!X2345?"
        let first = Data([1,8,0,14,32,0,2,5,2,88,33,163,35,24,0,3,2,4])
        let second = Data([2,5,0,9,6,0,1,2,1,63,21,2,0])
        let patch = try write("delta.xdelta",header("01234567",full) + first + second)
        let delta = try DeckDeltaDecoder(patch,in:root)
        let out = home.appendingPathComponent("result")
        try Data().write(to:out)
        let input = try root.read(source), output = try FileHandle(forUpdating:out)
        defer { try? input.close(); try? output.close() }
        let report = try delta.apply(source:input,output:output) { _ in }
        XCTAssertEqual(report.windows,2)
        XCTAssertEqual(try String(contentsOf:out,encoding:.utf8),full)
    }

    func testXdelta3SecondaryCompressionAndChecksum() throws {
        // xdelta3 3.1.1 -S lzma -A, source bytes 0...255 twice.
        let expected = (0..<60).map { String(format:"abc%02d",$0) }.joined()
        let delta = Data(base64Encoded:"1sPEAAECBIFEgiwHPzBLrAldDUT9N3pYWgAAAP8S2UECACEBDAAAAI+YQZzgAEMAH10AMJiIlBBtpZ9ZQv1Q35ya3Fk91unhEK1ZuOt5dlanPD39N3pYWgAAAP8S2UECACEBDAAAAI+YQZzgADwAEF0AAz4BmH7xCkCoZoIIOfUAADr9N3pYWgAAAP8S2UECACEBDAAAAI+YQZzgADkAK10AAAF+DCStyTgQ5n2ucG0bbTaiTWxOKjBbyQQctKYo3co57KxHgbJrkzgAAA==")!
        let src = Data(UInt8.min...UInt8.max)
        let source = try write("source.dat",src + src)
        let patch = try write("input.xdelta",delta)
        var plan = try DeckDeltaPackage.scan(root,folder:.root,single:patch)
        XCTAssertFalse(plan.ready)
        plan.mappings[0].target = source
        let batch = try DeckFileBatch(root,title:"xdelta")
        try plan.apply(to:batch)
        try batch.finish().commit(overwrite:true)
        XCTAssertEqual(try read("source.dat"),Data(expected.utf8))
        try XCTUnwrap(DeckFilePlan.latest(root)).undo()
        var bad = delta
        bad[15] ^= 1
        plan.mappings[0] = .init(patch:try write("input.xdelta",bad), header:plan.mappings[0].header, target:source)
        XCTAssertThrowsError(try plan.apply(to:DeckFileBatch(root,title:"checksum")))
    }

    func testLimitsAndInvalidTargetReferences() throws {
        let magic = Data([0xd6,0xc3,0xc4,0])
        let corrupt: [[UInt8]] = [[3,2], [0,3], [0,0,127], [4] + Array(repeating:255,count:12),
                         [0,2,1,0,5,0,0,0,0,0], [0,0,7,4,0,0,1,1,20,0],
                         [0,0,8,4,0,1,2,0,65,0,0], [0,0,8,4,0,1,2,0,65,0,127]]
        for bad in [Data()] + corrupt.map({ magic + Data($0) }) {
            let patch = try write("bad.xdelta",bad)
            XCTAssertThrowsError(try DeckDeltaDecoder(patch,in:root).inspect())
        }
    }
}
