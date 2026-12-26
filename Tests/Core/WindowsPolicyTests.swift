// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import XCTest
@testable import DeckCore

final class WindowsPolicyTests: XCTestCase {
    typealias Policy = DeckWindowsPolicy
    private var base: URL!
    private var game: URL!
    private var root: DeckFileRoot!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        game = base.appendingPathComponent("Comet")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        root = try .init(base: base, relative: DeckFilePath("Comet"), windows: "C:\\Games\\Comet")
    }
    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func le(_ value: Int, _ width: Int = 4) -> Data {
        Data((0..<width).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
    }

    private func makePack(_ method: String, version: Int = 4, flags: Int = 2,
                          windows: String? = nil, patch: Bool = false) -> Data {
        var fields = [("unrelated/key", "gl_compatibility"), ("rendering/renderer/rendering_method", method)]
        if let windows { fields.append(("rendering/renderer/rendering_method.windows", windows)) }
        var settings = Data("ECFG".utf8) + le(fields.count)
        for (key, text) in fields {
            let value = le(4) + le(text.utf8.count) + Data(text.utf8)
            settings += le(key.utf8.count) + Data(key.utf8)
            settings += le(value.count) + value
        }
        let path = Data("project.binary\0\0".utf8)
        var directory = le(1) + le(path.count) + path + le(0, 8) + le(settings.count, 8)
        directory += Data(repeating: 0, count: 16) + le(patch ? 4 : 0)
        var header = Data("GDPC".utf8) + le(version) + le(4) + le(6) + le(0) + le(flags)
        if version == 2 {
            header += le(96 + directory.count, 8) + Data(repeating: 0, count: 64)
            return header + directory + settings
        }
        header += le(112, 8) + le(112 + settings.count, 8) + Data(repeating: 0, count: 72)
        return header + settings + directory
    }

    private func parse(_ data: Data, embedded: Bool = false) throws -> Bool {
        let file = game.appendingPathComponent("pack")
        try data.write(to: file)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        return DeckGodotPack.usesDesktopGL(input, size: Int64(data.count), embedded: embedded)
    }

    private func exe(_ name: String, x86: Bool = false, pack: Data? = nil) throws {
        var bytes = Data(repeating: 0, count: 512)
        for (offset, value) in [(0,0x5a4d), (60,80), (80,0x4550), (84,x86 ? 0x14c : 0x8664),
                               (86,1), (100,0xf0), (102,2), (104,x86 ? 0x10b : 0x20b)] {
            bytes.replaceSubrange(offset..<(offset+2), with: le(value, 2))
        }
        if let pack { bytes += pack + le(pack.count, 8) + Data("GDPC".utf8) }
        let file = game.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
    }

    func testRendererIsASettingNotAStringInGameAssets() throws {
        for version in 2...4 {
            XCTAssertTrue(try parse(makePack("gl_compatibility", version: version)))
            XCTAssertFalse(try parse(makePack("forward_plus", version: version)))
        }
        XCTAssertTrue(try parse(makePack("mobile", windows: "gl_compatibility")))
        XCTAssertFalse(try parse(makePack("gl_compatibility", windows: "forward_plus")))
        XCTAssertFalse(try parse(makePack("gl_compatibility", patch: true)))
        for flags in [1, 3, 4, 8] { XCTAssertFalse(try parse(makePack("gl_compatibility", flags: flags))) }
    }

    func testDamagedAndUnsupportedPacksLeaveDefaultsAlone() throws {
        let pack = makePack("gl_compatibility")
        for end in [0, 39, 40, 96, 99, 112, 116, pack.count - 1] {
            XCTAssertFalse(try parse(pack.prefix(end)))
        }
        for slot in [0, 4, 8, 24, 32, 112, 116, 120, pack.count - 36, pack.count - 28] {
            var damaged = pack
            damaged.replaceSubrange(slot..<(slot + 8), with: le(Int.max, 8))
            XCTAssertFalse(try parse(damaged))
        }
        XCTAssertFalse(try parse(pack + le(Int.max, 8) + Data("GDPC".utf8), embedded: true))
    }

    func testUnknownLaunchChoicesAndSiblingLinksNeverBecomeTheProgram() throws {
        try exe("A.exe")
        try exe("B.exe")
        XCTAssertNil(try DeckWindowsProgram.resolve(root: root, target: nil, arguments: ""))
        let file = try DeckFilePath("A.exe")
        let program = try XCTUnwrap(DeckWindowsProgram.resolve(root: root, target: file, arguments: ""))
        let outside = base.appendingPathComponent("unrelated.pck")
        try makePack("gl_compatibility").write(to: outside)
        try fm.createSymbolicLink(at: game.appendingPathComponent("A.pck"), withDestinationURL: outside)
        XCTAssertFalse(try program.evidence { _ in [] }.godotGL)
        try exe("A.exe", pack: makePack("gl_compatibility"))
        XCTAssertThrowsError(try program.evidence { _ in [] })
        let fresh = try XCTUnwrap(DeckWindowsProgram.resolve(root: root, target: file, arguments: ""))
        XCTAssertTrue(try fresh.evidence { _ in [] }.godotGL)
    }

    func testArbitraryTitlesCompanionPacksAndMixedPrograms() throws {
        try exe("月光 Game.exe")
        try makePack("gl_compatibility").write(to: game.appendingPathComponent("月光 Game.pck"))
        try exe("support/util/config.exe", x86: true)
        let program = try XCTUnwrap(DeckWindowsProgram.resolve(root: root, target: nil, arguments: ""))
        let proof = try program.evidence { _ in ["dxgi.dll"] }
        XCTAssertTrue(proof.godotGL)
        XCTAssertTrue(proof.mixedBits)
        let env = Policy.defaults(for: proof, arguments: "", settings: [:], mapGiB: 512)
        XCTAssertEqual(env, [Policy.gl:"zink", Policy.gc:"400000000", Policy.gdi:"1"])
        try fm.moveItem(at: game.appendingPathComponent("support"), to: base.appendingPathComponent("support"))
        try fm.createSymbolicLink(at: game.appendingPathComponent("support"), withDestinationURL: base.appendingPathComponent("support"))
        XCTAssertFalse(try program.evidence { _ in [] }.mixedBits)
    }

    func testMixedGraphicsAndExplicitChoices() {
        let gl = Policy.Evidence(imports: ["opengl32.dll"])
        XCTAssertTrue(gl.wantsDesktopGL)
        for other in Policy.otherAPIs {
            XCTAssertFalse(Policy.Evidence(imports: ["opengl32.dll", other]).wantsDesktopGL)
        }
        for arg in ["--rendering-driver vulkan", "-dx11", "-force-d3d12", "--headless", "--rendering-method=forward_plus"] {
            XCTAssertNil(Policy.defaults(for: gl, arguments: arg, settings: [:], mapGiB: 512)[Policy.gl])
        }
        let mixed = Policy.Evidence(godotGL: true, mixedBits: true)
        for key in Policy.renderers {
            let user = [key: "off", "env." + Policy.gc: "80000000", "env." + Policy.gdi: "0"]
            XCTAssertTrue(Policy.defaults(for: mixed, arguments: "", settings: user, mapGiB: 512).isEmpty)
        }
        XCTAssertTrue(Policy.defaults(for: .init(), arguments: "", settings: ["env.COMPlus_GCRegionRange":"0"], mapGiB: 0).isEmpty)
        XCTAssertEqual(Policy.defaults(for: .init(), arguments: "", settings: [:], mapGiB: 454), [Policy.gc: "40000000"])
    }
}
