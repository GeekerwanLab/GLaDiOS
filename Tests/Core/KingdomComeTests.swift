// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class KingdomComeTests: XCTestCase {
    typealias Plan = DeckPoolLayout
    private let id = 1771300
    private let defaults = """
    pool = 768
    pool-above-window = 1
    pool-split = 1
    pool-split-retry = 1
    pool-page-fit = 1
    fence-chain = 1
    d3d12-upload-latch = 1
    d3d12-motion-tiles = 1
    """

    func testLiveDockGameOnly() {
        XCTAssertEqual(Plan.kingdomComeID, id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id))
        XCTAssertFalse(Plan.usesLaunchDefaults(id, dockGame: nil))
        XCTAssertFalse(Plan.usesLaunchDefaults(nil, dockGame: nil))
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true))
        XCTAssertNil(Plan.launchID(id, dockGame: 1, installing: false))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false), id)
        for (entry, dock) in [(id, nil as Int?), (id, 42), (42, id), (42, 42)] {
            XCTAssertNil(Plan.settings(nil, steamID: entry, active: nil, global: nil, dockGame: dock))
        }
        XCTAssertEqual(Plan.settings(nil, steamID: id, active: nil, global: nil, dockGame: id), defaults)
    }

    func testNoDuplicateOrTruncatedLaunchPolicy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        func settings(_ text: String? = nil, preview: Bool = false) -> String? {
            Plan.settings(text, steamID: id, active: active, global: global, dockGame: id, previewAllDefaults: preview)
        }
        XCTAssertEqual(settings("pool = 512"), "pool = 512\nfence-chain = 1\nd3d12-upload-latch = 1\nd3d12-motion-tiles = 1")
        XCTAssertEqual(settings("pool-split-retry = 0"),
                       "pool-split-retry = 0\n" + defaults.replacingOccurrences(of: "pool-split-retry = 1\n", with: ""))
        try Data("fence-chain = 6\r\n".utf8).write(to: global)
        try Data("pool-split = 0\n".utf8).write(to: active)
        XCTAssertEqual(settings(), "d3d12-upload-latch = 1\nd3d12-motion-tiles = 1")
        for override in ["d3d12-upload-latch = 0", "env.MADEIRA_D3D12_UPLOAD_LATCH = 0"] {
            XCTAssertEqual(settings(override), override + "\nd3d12-motion-tiles = 1")
        }
        for override in ["d3d12-motion-tiles = 0", "env.MADEIRA_D3D12_MOTION_TILES = 0"] {
            XCTAssertEqual(settings(override), override + "\nd3d12-upload-latch = 1")
            let disabled = "d3d12-upload-latch = 0\n" + override
            XCTAssertEqual(settings(disabled), disabled)
        }
        XCTAssertEqual(try String(contentsOf: active, encoding: .utf8), "pool-split = 0\n")
        try Data([0xff]).write(to: active)
        XCTAssertEqual(settings("original"), "original")
        try FileManager.default.removeItem(at: active)
        try FileManager.default.removeItem(at: global)
        let limit = 65_535 - defaults.utf8.count - 2
        let fits = "#" + String(repeating: "测", count: 5) + String(repeating: "a", count: limit - 16)
        XCTAssertEqual(settings(fits), fits + "\n" + defaults)
        XCTAssertEqual(settings(fits + "x"), fits + "x")
        XCTAssertEqual(settings(fits + "x", preview: true), fits + "x\n" + defaults)
    }

    func testBundledModuleOnlyAndExplicitSelectionsWin() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = folder.appendingPathComponent("Bin/Win64MasterMasterSteamPGO")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func args(_ user: String, app: Int = 1771300, key: UInt32 = 0, exe: String? = nil, valve: String? = nil) -> String {
            Plan.dockArguments(user, steamID: app, folder: folder, option: key, executable: exe, arguments: valve)
        }
        for file in ["KingdomCome.exe", "WHGameArm.dll", "WHGame.dll"] {
            XCTAssertEqual(args("-devmode"), "-devmode")
            try Data("test".utf8).write(to: bin.appendingPathComponent(file))
        }
        XCTAssertEqual(args(""), "+sys_dll_game WHGame")
        XCTAssertEqual(args("-devmode", key: 2, exe: #"Bin\Win64MasterMasterSteamPGO\KingdomCome.exe"#),
                       "-devmode +sys_dll_game WHGame")
        XCTAssertEqual(args("-a", app: 42), "-a")
        XCTAssertEqual(args("-a", key: 1), "-a")
        XCTAssertEqual(args("-a", exe: "Editor.exe"), "-a")
        XCTAssertEqual(args("-a", valve: "+SYS_DLL_GAME=WHGameArm"), "-a")
        XCTAssertEqual(args("+sys_dll_game MyModule"), "+sys_dll_game MyModule")
    }
}
