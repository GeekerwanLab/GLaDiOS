// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import DeckCore

final class GameFilesTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var game: URL!
    private var root: DeckFileRoot!
    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = base.appendingPathComponent("游戏 & 日本語")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        root = try DeckFileRoot(base: base, relative: DeckFilePath(game.lastPathComponent),
                                windows: "C:\\Steam\\steamapps\\common\\游戏 & 日本語")
    }
    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    @discardableResult private func fixture(_ name: String, _ text: String) throws -> DeckFileItem {
        let path = try DeckFilePath(name)
        let url = game.appendingPathComponent(path.string)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return .init(path: path, stamp: try XCTUnwrap(root.stamp(path)))
    }

    private func content(_ name: String) throws -> String {
        try String(contentsOf: game.appendingPathComponent(name), encoding: .utf8)
    }
    private func batch(_ name: String = "导入") throws -> DeckFileBatch { try .init(root, title: name) }
    private func undo() throws { try XCTUnwrap(DeckFilePlan.latest(root)).undo() }

    func testLocationAndExternalMapping() throws {
        for invalid in ["game.exe","Games/a.exe","users/player/saves/file.exe","windows/g.exe",
                        "external/SSD/setup.exe", "Program Files/Steam/steam.exe","C:\\absolute\\1.exe",
                        "steamapps/common/tool.exe","A/../escaped/game.exe","Program Files/Common Files/a.exe"] {
            XCTAssertThrowsError(try DeckInstallLocation(entry: invalid, steam: false), invalid)
        }
        XCTAssertThrowsError(try DeckInstallLocation(entry: "baregame", steam: true))
        let native = try DeckInstallLocation(entry: "Games/Game/Binaries/Win64/game.exe", steam: false)
        XCTAssertEqual(native.path.string, "Games/Game")
        let location = try DeckInstallLocation(entry: "External/外置盘/SteamLibrary/steamapps/common/游戏 & 日本語", steam: true)
        let url = base.appendingPathComponent(location.relative.string)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let other = try DeckInstallLocation(entry: location.path.string + "/another/run.exe", steam: false)
        let mapped = try location.open(drive: game, other: [other]) { name in
            XCTAssertEqual(name,"External/外置盘")
            return self.base
        }
        XCTAssertEqual(mapped.windowsPath(try DeckFilePath("补丁/setup.exe")),
                       "C:\\External\\外置盘\\SteamLibrary\\steamapps\\common\\游戏 & 日本語\\补丁\\setup.exe")
        XCTAssertThrowsError(try mapped.check(DeckFilePath("another/save.dat")))
        XCTAssertThrowsError(try mapped.check(.root, subtree: true))
        try fm.moveItem(at: url, to: base.appendingPathComponent("detached"))
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try mapped.list(.root))
        XCTAssertFalse(mapped.matches(root))
    }

    func testPathFoldMatchesPOSIXBytes() {
        let ascii = String(decoding: UInt8(0)...127, as: UTF8.self)
        for name in ["", ascii, "Game/DATA_01.INI", "Iİıi", "Cafe\u{301}/Straße.Σ", "CAFÉ/汉化.PAK"] {
            let expected = name.precomposedStringWithCanonicalMapping.folding(
                options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            XCTAssertEqual(Array(DeckFilePath.fold(name).utf8), Array(expected.utf8), name.debugDescription)
        }
    }

    func testNestedExclusionsRespectFoldedComponentBoundaries() throws {
        let exclusions = try [DeckFilePath("Données/Sub/Game"), DeckFilePath("Other")]
        let guarded = try DeckFileRoot(base: base, relative: DeckFilePath(game.lastPathComponent),
                                       windows: root.windows, excluded: exclusions)
        for name in ["DONNE\u{301}ES/sub/GAME", "données/SUB/game/save.dat", "other/a"] {
            let path = try DeckFilePath(name)
            XCTAssertThrowsError(try guarded.check(path))
            XCTAssertThrowsError(try guarded.check(path, subtree: true))
        }
        for parent in try [DeckFilePath.root, DeckFilePath("DONNÉES"), DeckFilePath("données/sub")] {
            XCTAssertNoThrow(try guarded.check(parent))
            XCTAssertThrowsError(try guarded.check(parent, subtree: true))
        }
        for sibling in ["données/sub/Game2", "données/subtitle", "Otherwise"] {
            XCTAssertNoThrow(try guarded.check(DeckFilePath(sibling), subtree: true))
        }
        XCTAssertFalse(guarded.matches(root))
    }

    func testFolderIdentityForBrowsingOnDifferentVolumes() async throws {
        func folder(_ inode: UInt64, device: Int32 = 7) throws -> DeckFileStamp {
            var status = stat()
            status.st_mode = mode_t(S_IFDIR)
            status.st_dev = device
            status.st_ino = inode
            return try DeckFileStamp(status)
        }
        let old = try folder(12), replacement = try folder(13), missing = try folder(0)
        func unexpected() -> Bool? { XCTFail("Unnecessary volume lookup"); return nil }
        XCTAssertTrue(old.matchesFolder(old, persistentIDs: unexpected()))
        XCTAssertFalse(replacement.matchesFolder(old, persistentIDs: true))
        XCTAssertFalse(replacement.matchesFolder(old, persistentIDs: nil))
        XCTAssertTrue(replacement.matchesFolder(old, persistentIDs: false))
        XCTAssertTrue(missing.matchesFolder(old, persistentIDs: unexpected()))
        XCTAssertTrue(old.matchesFolder(missing, persistentIDs: unexpected()))
        XCTAssertFalse(try folder(12, device: 8).matchesFolder(old, persistentIDs: unexpected()))

        let location = try XCTUnwrap(root)
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return Result { try location.list(.root, forDisplay: true, expecting: replacement) }
        }.value
        XCTAssertThrowsError(try cancelled.get()) { XCTAssertTrue($0 is CancellationError) }
    }

    func testListingKeepsNaturalOrderAndCountsOnlyNestedVaults() throws {
        try fixture("file10", "")
        try fixture("file2", "")
        try fixture("z/nested", "")
        for path in [".IDECK-changes", "z/.ideck-changes"] {
            try fm.createDirectory(at: game.appendingPathComponent(path), withIntermediateDirectories: false)
        }
        let listing = try root.list(.root)
        XCTAssertEqual(listing.items.map(\.name), ["z", "file2", "file10"])
        XCTAssertEqual(listing.skipped, 0)
        let nested = try root.list(DeckFilePath("z"))
        XCTAssertEqual(nested.items.map(\.name), ["nested"])
        XCTAssertEqual(nested.skipped, 1)
    }

    @MainActor
    func testCancelledEmptyListingStillAllowsRollbackEnumeration() async throws {
        let location = try XCTUnwrap(root)
        let (listing, names) = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return (Result { try location.list(.root) },
                    Result { try location.withRoot(DeckFileRoot.names) })
        }.value
        XCTAssertThrowsError(try listing.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try names.get(), [])
    }

    func testWindowsNamesAndLinkBoundary() throws {
        for name in ["", ".", "..", "a/../file", "/tmp", #"\\server\share"#, "d:\\drive", "dir//entry",
                     ".IDECK-changes", "a\0b", "nUL.foo", "com¹.bat", "LPT2", "game:stream", "a.","a ", "C?",
                     "setup\u{202e}txt.exe", "\u{2067}x.exe"] {
            XCTAssertThrowsError(try DeckFilePath(name), name)
        }
        let original = try fixture("正常.txt", "abc")
        XCTAssertEqual(try root.sha256(original), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let external = base.appendingPathComponent("save.dat")
        try Data("safe".utf8).write(to: external)
        try fm.createSymbolicLink(at: game.appendingPathComponent("跳转"), withDestinationURL: base)
        try fm.linkItem(at: external, to: game.appendingPathComponent("alias"))
        XCTAssertThrowsError(try root.list(DeckFilePath("跳转")))
        XCTAssertThrowsError(try root.stamp(DeckFilePath("alias")))
        XCTAssertThrowsError(try batch().add(game.appendingPathComponent("跳转"), to: .root))
        XCTAssertThrowsError(try batch().add(external, to: .root))
        XCTAssertEqual(try root.list(.root).skipped, 2)
        XCTAssertEqual(try String(contentsOf: external, encoding: .utf8), "safe")
    }

    func testOverwriteBackupAndLaterSave() throws {
        try fixture("Data.win","original")
        let assets = base.appendingPathComponent("补丁")
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        try Data("patched".utf8).write(to: assets.appendingPathComponent("data.win"))
        try Data("extra".utf8).write(to: assets.appendingPathComponent("extra.txt"))
        let task = try batch()
        for name in ["data.win","extra.txt"] { try task.add(assets.appendingPathComponent(name), to: .root) }
        try task.add(assets, to: DeckFilePath("子文件夹"))
        let plan = try task.finish()
        XCTAssertEqual(plan.conflicts, ["Data.win"])
        XCTAssertThrowsError(try plan.commit(overwrite: false))
        XCTAssertEqual(try content("Data.win"),"original")
        try plan.commit(overwrite: true)
        XCTAssertEqual(try content("Data.win"),"patched")
        XCTAssertEqual(try content("子文件夹/补丁/extra.txt"), "extra")
        try undo()
        XCTAssertEqual(try content("Data.win"),"original")
        XCTAssertNil(try root.stamp(DeckFilePath("子文件夹")))
        XCTAssertNil(try DeckFilePlan.latest(root))

        let next = try batch()
        try next.add(assets.appendingPathComponent("data.win"), to: .root)
        try next.finish().commit(overwrite: true)
        try fixture("Data.win","a new save")
        XCTAssertThrowsError(try undo())
        XCTAssertEqual(try content("Data.win"),"a new save")
    }

    func testCopyMoveDeleteAndUndo() throws {
        let file = try fixture("文件夹/汉化.exe","text")
        let folder = try XCTUnwrap(root.list(.root).items.first)
        let bad = try batch()
        XCTAssertThrowsError(try bad.copy(folder, to: DeckFilePath("文件夹/child")))
        XCTAssertThrowsError(try bad.relocate(folder, to: DeckFilePath("文件夹/child")))
        let create = try batch("新建")
        try create.directory(DeckFilePath("mods"), requireNew: true)
        try create.finish().commit(overwrite: false)
        let copy = try batch("复制")
        try copy.copy(folder, to: DeckFilePath("mods/副本"))
        try copy.finish().commit(overwrite: false)
        let rename = try batch("移动")
        try rename.relocate(file, to: DeckFilePath("mods/日本語 程序.exe"))
        try rename.finish().commit(overwrite: false)
        XCTAssertNil(try root.stamp(file.path))
        XCTAssertEqual(try content("mods/日本語 程序.exe"),"text")
        let mods = try XCTUnwrap(root.list(.root).items.first { $0.name == "mods" })
        let remove = try batch("删除")
        try remove.relocate(mods, to: nil)
        try remove.finish().commit(overwrite: false)
        XCTAssertNil(try root.stamp(mods.path))
        try undo()
        XCTAssertEqual(try content("mods/副本/汉化.exe"),"text")
        try undo()
        XCTAssertEqual(try content("文件夹/汉化.exe"),"text")
        try undo()
        try undo()
        XCTAssertNil(try root.stamp(mods.path))
    }

    func testMidCommitConflictRollsBackAndResumesInterruptedUndo() throws {
        try fixture("game.dat", "before")
        func prepare() throws -> DeckFilePlan {
            let task = try batch()
            for name in ["game.dat","sub/one","sub/two","future"] {
                try task.file(DeckFilePath(name), size: 3) { try $0.write(contentsOf: Data("new".utf8)) }
            }
            return try task.finish()
        }
        let failed = try prepare()
        try fixture("future","a newer file")
        XCTAssertThrowsError(try failed.commit(overwrite: true))
        failed.discard()
        XCTAssertEqual(try content("game.dat"),"before")
        XCTAssertEqual(try content("future"),"a newer file")
        XCTAssertNil(try root.stamp(DeckFilePath("sub")))
        let good = try prepare()
        try good.commit(overwrite: true)
        let journal = game.appendingPathComponent(DeckFilePath.vault + "/" + good.id.uuidString)
        try fm.moveItem(at: journal.appendingPathComponent("done"), to: journal.appendingPathComponent("pending"))
        XCTAssertTrue(try XCTUnwrap(DeckFilePlan.latest(root)).interrupted)
        XCTAssertThrowsError(try batch())
        try undo()
        XCTAssertEqual(try content("game.dat"),"before")
        XCTAssertEqual(try content("future"),"a newer file")
        XCTAssertNil(try root.stamp(DeckFilePath("sub")))
    }

    func testDuplicateAndOutOfSpaceDoNotTouchOriginal() throws {
        let file = try fixture("first","sample")
        let task = try batch()
        try task.copy(file, to: DeckFilePath("测试/É.txt"))
        XCTAssertThrowsError(try task.copy(file, to: DeckFilePath("测试/e\u{301}.TXT")))
        try task.copy(file, to: DeckFilePath("Assets/STRASSE.INI"))
        for alias in ["assets/strasse.ini", "ASSETS/Straße.ini"] {
            XCTAssertThrowsError(try task.copy(file, to: DeckFilePath(alias))) {
                XCTAssertEqual($0 as? DeckFileError, .duplicate)
            }
        }
        XCTAssertThrowsError(try task.file(DeckFilePath("oversize"), size: Int64.max) { _ in XCTFail() })
        XCTAssertThrowsError(try task.file(DeckFilePath("short"), size: 999) { _ in })
        try task.finish().discard()
        XCTAssertEqual(try root.list(.root).items.map(\.name), ["first"])
        XCTAssertNil(try DeckFilePlan.latest(root))
    }

    func testUndoChecksEntireNewTreeBeforeMovingAnyFiles() throws {
        try fixture("current.dat", "before")
        let update = try batch("安装")
        for item in ["mod/texts/menu.txt", "current.dat"] {
            try update.file(DeckFilePath(item), size: 5) { try $0.write(contentsOf: Data("after".utf8)) }
        }
        let operation = try update.finish()
        try operation.commit(overwrite: true)
        // A game created a save in a folder originally added by the patch.
        try fixture("mod/texts/save.sav", "new progress")
        XCTAssertThrowsError(try undo())
        XCTAssertEqual(try content("mod/texts/save.sav"), "new progress")
        XCTAssertEqual(try content("mod/texts/menu.txt"), "after")
        XCTAssertEqual(try content("current.dat"), "after")
        XCTAssertEqual(try DeckFilePlan.latest(root)?.interrupted, false)
        try fm.moveItem(at: game.appendingPathComponent("mod/texts/save.sav"),
                        to: game.appendingPathComponent("save.sav"))
        try undo()
        XCTAssertEqual(try content("current.dat"), "before")
        XCTAssertEqual(try content("save.sav"), "new progress")
        XCTAssertNil(try root.stamp(DeckFilePath("mod")))
    }

    func testDirectoryMoveRejectsDelayedChangesAndNestedHistory() throws {
        try fixture("one/item.txt", "a")
        let folder = try XCTUnwrap(root.list(.root).items.first)
        let update = try batch("重命名")
        try update.relocate(folder, to: DeckFilePath("two"))
        let plan = try update.finish()
        try fixture("one/progress.sav", "new")
        XCTAssertThrowsError(try plan.commit(overwrite: false))
        plan.discard()
        XCTAssertEqual(try content("one/progress.sav"), "new")
        XCTAssertNil(try root.stamp(DeckFilePath("two")))
        try fm.createDirectory(at: game.appendingPathComponent("one/.ideck-changes"), withIntermediateDirectories: false)
        XCTAssertThrowsError(try batch().relocate(folder, to: nil))
    }

    func testDiscardBackupKeepsCurrentFilesAndOlderReceipts() throws {
        try fixture("game.dat", "before")
        try fixture("directory/nested/a.dat", "keep")
        let folder = try XCTUnwrap(root.list(.root).items.first { $0.name == "directory" })
        let delete = try batch("删除")
        try delete.relocate(folder, to: nil)
        let first = try delete.finish()
        try first.commit(overwrite: false)
        XCTAssertEqual(first.savedBytes, 4)
        let replace = try batch()
        try replace.file(DeckFilePath("game.dat"), size: 6) { try $0.write(contentsOf: Data("update".utf8)) }
        let second = try replace.finish()
        try second.commit(overwrite: true)
        XCTAssertThrowsError(try first.discardBackup())
        XCTAssertEqual(second.savedBytes, 6)
        try fixture("game.dat", "later save")
        try second.discardBackup()
        XCTAssertEqual(try content("game.dat"), "later save")
        XCTAssertEqual(try DeckFilePlan.latest(root)?.id, first.id)
        try first.discardBackup()
        XCTAssertNil(try DeckFilePlan.latest(root))
        XCTAssertNil(try root.stamp(folder.path))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: game.appendingPathComponent(DeckFilePath.vault).path).isEmpty)
    }

    func testBackupPurgeRefusesUnexpectedChildrenAndResumesInterruption() throws {
        try fixture("folder/one.dat", "one")
        try fixture("folder/two.dat", "two")
        let directory = try XCTUnwrap(root.list(.root).items.first)
        let deletion = try batch("删除")
        try deletion.relocate(directory, to: nil)
        let plan = try deletion.finish()
        try plan.commit(overwrite: false)
        let slots = game.appendingPathComponent(DeckFilePath.vault + "/" + plan.id.uuidString)
        let backup = slots.appendingPathComponent("0.old")
        let link = backup.appendingPathComponent("extra")
        let protected = base.appendingPathComponent("outside.sav")
        try Data("original".utf8).write(to: protected)
        try fm.createSymbolicLink(at: link, withDestinationURL: protected)
        XCTAssertThrowsError(try plan.discardBackup())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: backup.path).count, 3)
        try fm.removeItem(at: link)
        try fm.moveItem(at: slots.appendingPathComponent("done"), to: slots.appendingPathComponent("discarding"))
        try fm.removeItem(at: backup.appendingPathComponent("one.dat"))
        let resumed = try XCTUnwrap(DeckFilePlan.latest(root))
        XCTAssertTrue(resumed.interrupted && resumed.discarding)
        XCTAssertThrowsError(try resumed.undo())
        XCTAssertThrowsError(try batch())
        try resumed.discardBackup()
        XCTAssertNil(try DeckFilePlan.latest(root))
        XCTAssertEqual(try Data(contentsOf: protected), Data("original".utf8))
    }
}
