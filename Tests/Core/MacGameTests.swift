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
}
