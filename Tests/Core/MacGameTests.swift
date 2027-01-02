import Foundation
import XCTest
@testable import DeckCore

final class MacGameTests: XCTestCase {
    func testOnDemandReadsPreserveFreeSpaceDownToTheLastBlock() {
        let unit: UInt32 = 16_384
        let reserve = DeckMacPacks.reserve / UInt64(unit)
        XCTAssertFalse(DeckMacPacks.canStore(bytes: 1, blockSize: unit, availableBlocks: reserve))
        XCTAssertTrue(DeckMacPacks.canStore(bytes: unit, blockSize: unit, availableBlocks: reserve + 1))
        XCTAssertFalse(DeckMacPacks.canStore(bytes: unit + 1, blockSize: unit, availableBlocks: reserve + 1))
        XCTAssertTrue(DeckMacPacks.canStore(bytes: unit + 1, blockSize: unit, availableBlocks: reserve + 2))
        XCTAssertFalse(DeckMacPacks.canStore(bytes: 1, blockSize: 0, availableBlocks: .max))
        XCTAssertTrue(DeckMacPacks.canStore(bytes: .max, blockSize: unit, availableBlocks: .max))
    }

    func testSparseResourcesCanOnlyBeDataInThePinnedMacDepot() {
        XCTAssertEqual(DeckMacPacks.build, DeckMacJIT.baldursGate.build)
        XCTAssertEqual(DeckMacPacks.files.count, 28)
        XCTAssertEqual(DeckMacPacks.bytes, 150_350_827_931)
        for (name, size) in DeckMacPacks.files {
            XCTAssertTrue(name.hasPrefix("Baldur's Gate 3.app/Contents/Data/"))
            XCTAssertTrue(name.hasSuffix(".pak"))
            XCTAssertFalse(name.contains(".."))
            XCTAssertGreaterThan(size, 2 << 30)
            XCTAssertTrue(DeckMacPacks.preload(name, offset: 0, length: 16))
            XCTAssertFalse(DeckMacPacks.preload(name, offset: .max, length: 16))
            XCTAssertFalse(DeckMacPacks.preload(name, offset: size - 1, length: 2))
            XCTAssertFalse(DeckMacPacks.preload(name, offset: 0, length: 0))
            let index = DeckMacPacks.indexBytes[name] ?? 0
            let spans = DeckMacPacks.startup[name] ?? []
            func touched(_ range: Range<UInt64>) -> Bool { spans.contains { $0.overlaps(range) } }
            XCTAssertEqual(DeckMacPacks.preload(name, offset: size - 16, length: 16),
                           index > 0 || touched((size - 16)..<size))
            if index > 0 {
                XCTAssertEqual(DeckMacPacks.preload(name, offset: size - index - 16, length: 16),
                               touched((size - index - 16)..<(size - index)))
                XCTAssertTrue(DeckMacPacks.preload(name, offset: size - index - 15, length: 16))
            }
            var previous: UInt64 = 0
            for span in spans {
                XCTAssertGreaterThanOrEqual(span.lowerBound, previous)
                XCTAssertLessThan(span.lowerBound, span.upperBound)
                XCTAssertLessThanOrEqual(span.upperBound, size)
                if span.lowerBound > 1 {
                    XCTAssertTrue(DeckMacPacks.preload(name, offset: span.lowerBound - 1, length: 2))
                    XCTAssertEqual(DeckMacPacks.preload(name, offset: span.lowerBound - 1, length: 1),
                                   span.lowerBound > size - index)
                }
                XCTAssertTrue(DeckMacPacks.preload(name, offset: span.upperBound - 1, length: 1))
                previous = span.upperBound
            }
        }
        XCTAssertEqual(DeckMacPacks.startup.count, 27)
        XCTAssertTrue(Set(DeckMacPacks.startup.keys).isSubset(of: DeckMacPacks.files.keys))
        XCTAssertTrue((2_900_000_000...4_100_000_000).contains(DeckMacPacks.estimatedCache))
        XCTAssertEqual(DeckMacPacks.indexBytes.count, 7)
        XCTAssertTrue(Set(DeckMacPacks.indexBytes.keys).isSubset(of: DeckMacPacks.files.keys))
        XCTAssertFalse(DeckMacPacks.preload("other.pak", offset: 0, length: 16))
        for name in ["Localization/English_Animations.pak", "Localization/Voice.pak"] {
            let path = DeckMacPacks.prefix + name
            let size = DeckMacPacks.files[path]!
            XCTAssertTrue(DeckMacPacks.preload(path, offset: size - (12 << 20), length: 1 << 20))
        }
    }

    func testPackReadsCoverExactlyTheRequestedChunks() throws {
        let index = try XCTUnwrap(DeckMacChunkIndex(size: 16, spans: [(8, 1), (9, 7), (0, 5), (5, 3)]))
        for start in 0...16 {
            for end in start...16 {
                let indices = try XCTUnwrap(index.intersecting(offset: UInt64(start), length: UInt64(end - start)))
                let expected = [2, 3, 0, 1].filter { i in
                    [8..<9, 9..<16, 0..<5, 5..<8][i].overlaps(start..<end) && start < end
                }
                XCTAssertEqual(Array(indices), expected)
            }
        }
        XCTAssertNil(index.intersecting(offset: 15, length: 2))
        XCTAssertNil(index.intersecting(offset: 16, length: .max))
        XCTAssertNil(index.intersecting(offset: .max, length: 0))
        XCTAssertNil(DeckMacChunkIndex(size: .max, spans: [(0, 5)]))
        XCTAssertNil(DeckMacChunkIndex(size: 8, spans: [(0, 0), (0, 8)]))
        XCTAssertNil(DeckMacChunkIndex(size: 8, spans: [(0, 4), (3, 5)]))
        XCTAssertNil(DeckMacChunkIndex(size: 8, spans: [(0, 4), (5, 3)]))
        XCTAssertNil(DeckMacChunkIndex(size: 8, spans: [(0, 5)]))
        XCTAssertNil(DeckMacChunkIndex(size: 8, spans: [(0, 9)]))
    }

    func testJITRequiresExactCatalogEntryAndContiguousPool() throws {
        let profiles = DeckMacJIT.allCases
        XCTAssertTrue(Set(profiles.map(\.rawValue)).isSuperset(of: [1091500, 1086940, 1145350]))
        let hades = DeckMacJIT.hades
        XCTAssertEqual(hades.build.buildID, 25481925)
        XCTAssertEqual(hades.build.depotID, 1145355)
        XCTAssertEqual(hades.build.manifestID, 6074399018039939872)
        XCTAssertEqual(hades.mainPath, "Hades II.app/Contents/MacOS/Hades II")
        XCTAssertEqual(hades.poolBytes, 131 << 20)
        XCTAssertTrue(hades.additionalDepots.isEmpty)
        XCTAssertNil(DeckMacJIT(rawValue: 0))
        for profile in profiles {
            let build = profile.build
            XCTAssertTrue(build.valid)
            XCTAssertEqual(build.appID, profile.rawValue)
            XCTAssertEqual(DeckMacGame.bundle(profile.mainPath), build.bundle)
            XCTAssertEqual(DeckMacJIT.profile(build), profile)
            XCTAssertFalse(profile.additionalDepots.keys.contains(build.depotID))
            let original = try JSONEncoder().encode(build)
            for key in ["appID", "buildID", "depotID", "manifestID", "bundle"] {
                var value = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
                if key == "bundle" { value[key] = "Another.app" } else { value[key] = 1 }
                let changed = try JSONDecoder().decode(DeckMacGame.Build.self,
                    from: JSONSerialization.data(withJSONObject: value))
                XCTAssertTrue(changed.valid)
                XCTAssertNil(DeckMacJIT.profile(changed), key)
            }
            let size = profile.imageBytes
            XCTAssertGreaterThan(size, 0)
            XCTAssertEqual(profile.poolBytes % (1 << 20), 0)
            XCTAssertTrue(profile.fits(pool: profile.poolBytes, gap: nil, secondGap: nil))
            XCTAssertTrue(profile.fits(pool: size, gap: size, secondGap: nil))
            XCTAssertFalse(profile.fits(pool: size - 1, gap: nil, secondGap: nil))
            XCTAssertFalse(profile.fits(pool: profile.poolBytes, gap: size - 1, secondGap: size))
            XCTAssertFalse(profile.fits(pool: profile.poolBytes, gap: size, secondGap: 0))
        }
    }

    func testPICSRequiresExplicitAppleSilicon() {
        XCTAssertTrue(DeckMacGame.advertisesArm(os: "windows,macos", extended: "macosapplesilicon"))
        XCTAssertTrue(DeckMacGame.advertisesArm(os: "MacOS, Windows", extended: "macos64, MacOSAppleSilicon"))
        for (os, flags) in [("windows", "macosapplesilicon"), ("macos", "macos64"),
                            ("macos", "64"), ("macos", ""), ("macos", "nomacosapplesilicon"),
                            ("nomacos", "macosapplesilicon")] {
            XCTAssertFalse(DeckMacGame.advertisesArm(os: os, extended: flags))
        }
    }

    func testAppPath() {
        for root in ["Baldur's Gate 3.app", "Cyberpunk2077.app", "发行版/Game.app"] {
            XCTAssertEqual(DeckMacGame.bundle(root), root)
            XCTAssertEqual(DeckMacGame.bundle(root + "/Contents/MacOS/Game"), root)
        }
        for invalid in ["", ".app", "../Game.app", "a/../b.app", "Game.app.exe", "file:///Game.app",
                        "/Game.app", "C:\\Games\\A.app", "Game.app/other", "x.app/Contents/MacOS/..",
                        "a.app//Contents/MacOS/game", "x\0.app", String(repeating: "a", count: 1024) + ".app"] {
            XCTAssertNil(DeckMacGame.bundle(invalid), invalid)
        }
    }

    func testMacLaunchBundleMarkerCase() {
        let entry = DeckMacGame.Entry.application("Release/Original.app")
        XCTAssertEqual(DeckMacGame.Entry(#"Release\Original.app\contents\MacOS\Game"#), entry)
        XCTAssertEqual(DeckMacGame.Entry("./Release/Original.app/CONTENTS/macos/Game"), entry)
        for path in ["a.app/Content/MacOS/Game", "a.app/Contents/bin/Game", "a.app/contents//macos/Game",
                     "a.app/contents/macos/../Game", "a.app/contents/macos/sub/Game"] {
            XCTAssertNil(DeckMacGame.Entry(path), path)
        }
    }

    func testLaunchEntryIsOnlyAComparisonKey() {
        XCTAssertEqual(DeckMacGame.Entry("./Release.app"), .application("Release.app"))
        XCTAssertEqual(DeckMacGame.Entry(".\\Release.app\\Contents\\MacOS\\Game"), .application("Release.app"))
        XCTAssertEqual(DeckMacGame.Entry("game"), .standalone("game"))
        XCTAssertEqual(DeckMacGame.Entry("./game.bin"), .standalone("game.bin"))
        for path in ["", ".", "..", ".app", ".hidden", "../Game", "./../Game", "sub/Game",
                     "/Game", "sub\\Game", "././game", "game.exe", "x:y", "x\0y", "bad\n",
                     "Release.app/Contents/MacOS/../Game", String(repeating: "a", count: 256)] {
            XCTAssertNil(DeckMacGame.Entry(path), path)
        }
    }

    func testInstallRepairAndResume() {
        typealias OS = DeckMacGame.Platform
        func choose(_ installed: OS?, _ paused: OS?, mac: Bool = true, windows: Bool = true) -> OS? {
            DeckMacGame.select(installed: installed, partial: paused, macReady: mac, windowsAvailable: windows)
        }
        XCTAssertEqual(choose(nil, nil), .macos)
        XCTAssertEqual(choose(nil, nil, mac: false), .windows)
        XCTAssertNil(choose(nil, nil, mac: false, windows: false))
        XCTAssertEqual(choose(nil, nil, windows: false), .macos)
        for os in [OS.macos, .windows] {
            XCTAssertEqual(choose(os, nil), os)
            XCTAssertEqual(choose(nil, os), os)
            XCTAssertEqual(choose(os, os), os)
            XCTAssertNil(choose(os, nil, mac: os != .macos, windows: os != .windows))
            XCTAssertNil(choose(nil, os, mac: os != .macos, windows: os != .windows))
        }
        XCTAssertNil(choose(.windows, .macos))
        XCTAssertNil(choose(.macos, .windows))
        XCTAssertEqual(DeckMacGame.select(installed: nil, partial: nil, macReady: true,
                                          windowsAvailable: true, windowsRequested: true), .windows)
        XCTAssertEqual(DeckMacGame.select(installed: .macos, partial: nil, macReady: true,
                                          windowsAvailable: true, windowsRequested: true), .macos)
        XCTAssertEqual(DeckMacGame.select(installed: nil, partial: .macos, macReady: true,
                                          windowsAvailable: true, windowsRequested: true), .macos)
    }

    func testUntrustedBundleIsDataOnly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Game.app/Contents")
        let binary = folder.appendingPathComponent("MacOS/Game")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        func writeInfo(_ value: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": value],
                                                           format: .binary, options: 0)
            try data.write(to: folder.appendingPathComponent("Info.plist"))
        }
        func path() -> URL? { DeckMacBundle.executable(in: root, bundle: "Game.app") }
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: binary)
        XCTAssertNil(path())
        for invalid in ["", ".", "..", "../MacOS/Game", "/Game", "a:b", "a\\b", "a\0b"] {
            try writeInfo(invalid)
            XCTAssertNil(path())
        }
        try writeInfo("Game")
        XCTAssertEqual(try XCTUnwrap(path()).lastPathComponent, "Game")
        XCTAssertFalse(DeckMacBundle.isArmMacExecutable(binary))
        try fm.removeItem(at: binary)
        try fm.createSymbolicLink(at: binary, withDestinationURL: URL(fileURLWithPath: "/bin/ls"))
        XCTAssertNil(path())
    }

    func testJITDepotsIncludeAdditionalAndMain() {
        XCTAssertEqual(DeckMacJIT.cyberpunk.depots, [
            1460472: 3451253398464153002,
            2060314: 8032825071137838012,
        ])
        XCTAssertEqual(DeckMacJIT.baldursGate.depots, [1419660: 5468883675204510539])
        XCTAssertEqual(DeckMacJIT.hades.depots, [1145355: 6074399018039939872])
    }

    func testSparseScanAndComplete() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let block: UInt64 = 16_384
        let size = Int64(block * 6)

        // Empty file is complete.
        let empty = root.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        XCTAssertEqual(DeckMacJIT.sparseScan(empty, size: 0), .complete)
        XCTAssertTrue(DeckMacJIT.complete(empty, size: 0))

        // Non-sparse file filled with all-zero bytes via pwrite is complete.
        let zeroFull = root.appendingPathComponent("zero-full.bin")
        let zfd = open(zeroFull.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(zfd, 0)
        let zeroes = Data(count: Int(size))
        let wroteZeroes = zeroes.withUnsafeBytes { pwrite(zfd, $0.baseAddress!, Int(size), 0) }
        close(zfd)
        XCTAssertEqual(wroteZeroes, Int(size))
        XCTAssertEqual(DeckMacJIT.sparseScan(zeroFull, size: size), .complete)
        XCTAssertTrue(DeckMacJIT.complete(zeroFull, size: size))

        // Whole-file ftruncate sparse file.
        let wholeHole = root.appendingPathComponent("whole-hole.bin")
        let hfd = open(wholeHole.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(hfd, 0)
        XCTAssertEqual(ftruncate(hfd, off_t(size)), 0)
        close(hfd)
        XCTAssertEqual(DeckMacJIT.sparseScan(wholeHole, size: size), .holes([0..<UInt64(size)]))
        XCTAssertFalse(DeckMacJIT.complete(wholeHole, size: size))

        func punchHole(_ fd: Int32, offset: UInt64, length: UInt64) {
            var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(offset), fp_length: off_t(length))
            XCTAssertEqual(fcntl(fd, F_PUNCHHOLE, &hole), 0)
        }

        // Internal single hole (block 2).
        let singleHole = root.appendingPathComponent("single-hole.bin")
        let sfd = open(singleHole.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(sfd, 0)
        let fill = Data(repeating: 0xAB, count: Int(block))
        fill.withUnsafeBytes { raw in
            for idx in 0..<6 {
                XCTAssertEqual(pwrite(sfd, raw.baseAddress!, Int(block), off_t(UInt64(idx) * block)), Int(block))
            }
        }
        punchHole(sfd, offset: block * 2, length: block)
        close(sfd)
        XCTAssertEqual(DeckMacJIT.sparseScan(singleHole, size: size), .holes([(block * 2)..<(block * 3)]))
        XCTAssertFalse(DeckMacJIT.complete(singleHole, size: size))

        // Multiple holes including a trailing hole (blocks 1 and 4..5).
        let multiHole = root.appendingPathComponent("multi-hole.bin")
        let mfd = open(multiHole.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(mfd, 0)
        fill.withUnsafeBytes { raw in
            for idx in 0..<6 {
                XCTAssertEqual(pwrite(mfd, raw.baseAddress!, Int(block), off_t(UInt64(idx) * block)), Int(block))
            }
        }
        punchHole(mfd, offset: block, length: block)
        punchHole(mfd, offset: block * 4, length: block * 2)
        close(mfd)
        XCTAssertEqual(
            DeckMacJIT.sparseScan(multiHole, size: size),
            .holes([block..<(block * 2), (block * 4)..<(block * 6)])
        )
        XCTAssertEqual(DeckMacJIT.sparseScan(multiHole, size: size, maxSpans: 1), .invalid)

        // Missing file, wrong size, negative size, symlink, and directory are invalid.
        XCTAssertEqual(DeckMacJIT.sparseScan(root.appendingPathComponent("missing.bin"), size: size), .invalid)
        XCTAssertEqual(DeckMacJIT.sparseScan(zeroFull, size: size + 1), .invalid)
        XCTAssertEqual(DeckMacJIT.sparseScan(zeroFull, size: -1), .invalid)
        XCTAssertEqual(DeckMacJIT.sparseScan(root, size: 0), .invalid)
        let link = root.appendingPathComponent("link.bin")
        try fm.createSymbolicLink(at: link, withDestinationURL: zeroFull)
        XCTAssertEqual(DeckMacJIT.sparseScan(link, size: size), .invalid)
        XCTAssertFalse(DeckMacJIT.complete(link, size: size))
    }

    func testEngineSelectionFollowsStagedFilesAcrossNames() {
        for name in ["Example", "A New Game", "小岛"] {
            let prefix = "Release/" + name + ".app/Contents/"
            for stage in ["UE", "UE4"] {
                let library = prefix + stage + "/Engine/Binaries/ThirdParty/Audio/Mac/libAudio.dylib"
                let pack = prefix + stage + "/" + name + "/Content/Paks/base.pak"
                for files in [[library, pack], [pack, library]] {
                    var layout = DeckMacGame.EngineLayout(prefix: prefix)
                    for file in files { layout.include(file, .file(1)) }
                    XCTAssertEqual(layout.engine(linked: [], godot: false), .unreal)
                    layout.include(prefix + stage + "/Engine/Content/Paks/Base.pak", .file(2))
                    XCTAssertEqual(layout.engine(linked: [], godot: false), .unreal)
                    XCTAssertEqual(layout.engine(linked: [prefix + "Frameworks/UnityPlayer.dylib"],
                                                 godot: false), .unity)
                    XCTAssertEqual(layout.engine(linked: [], godot: true), .godot)
                }
            }
        }
    }

    func testEngineLayoutRejectsMixedAndIncompleteEvidence() {
        let prefix = "Library/Demo.app/Contents/"
        let third = prefix + "UE/Engine/Binaries/ThirdParty"
        let library = third + "/Audio/Mac/libAudio.dylib"
        let pack = prefix + "UE/Demo/Content/Paks/base.pak"
        let other = prefix + "UE4/Demo/Content/Paks/base.pak"
        func detect(_ files: [String], root: String? = nil) -> DeckMacGame.Engine {
            var layout = DeckMacGame.EngineLayout(prefix: root ?? prefix)
            for file in files { layout.include(file, .file(1)) }
            return layout.engine(linked: [], godot: false)
        }
        XCTAssertEqual(detect([library, pack], root: ""), .generic)
        for files in [[pack], [library], [library, pack + ".old"], [third, pack], [library, other],
                      [library, pack, other], [library, pack, prefix + "UE4/Engine/Binaries/ThirdParty/Test"],
                      [library, pack, prefix + "UE/Second/Content/Paks/Another.pak"],
                      [library, "Other.app/Contents/UE/Demo/Content/Paks/base.pak"]] {
            XCTAssertEqual(detect(files), .generic)
        }
        var layout = DeckMacGame.EngineLayout(prefix: prefix)
        layout.include(third, .directory)
        for kind in [DeckMacGame.EngineLayout.Kind.directory, .link, .file(0)] {
            layout.include(pack, kind)
            XCTAssertEqual(layout.engine(linked: [], godot: false), .generic)
        }
        layout.include(pack, .file(1))
        XCTAssertEqual(layout.engine(linked: [], godot: false), .unreal)
    }
}
