// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class MetroExodusTests: XCTestCase {
    private typealias Plan = DeckPoolLayout
    private let id = 412020
    private let enhanced = 1449560

    func testSteamAndDeviceMatch() {
        XCTAssertEqual(Plan.metroExodusID, id)
        XCTAssertTrue(Plan.needsFirstPlayProfile(id, isMetroPhone: true))
        XCTAssertFalse(Plan.needsFirstPlayProfile(id, isMetroPhone: false))
        XCTAssertFalse(Plan.needsFirstPlayProfile(enhanced, isMetroPhone: true))
        XCTAssertTrue(Plan.needsFirstPlayProfile(Plan.kingdomComeID, isMetroPhone: false))
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true, isMetroPhone: true))
        XCTAssertNil(Plan.launchID(id, dockGame: nil, installing: false, isMetroPhone: true))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false, isMetroPhone: true), id)
        XCTAssertEqual(Plan.launchID(id, dockGame: nil, installing: false, isMetroPhone: false), id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id, isMetroPhone: true))
        for (entry, dock, phone) in [(id, nil as Int?, true), (id, enhanced, true),
                                    (enhanced, id, true), (enhanced, enhanced, true), (id, id, false)] {
            XCTAssertFalse(Plan.usesLaunchDefaults(entry, dockGame: dock, isMetroPhone: phone))
            XCTAssertEqual(Plan.settings("saved", steamID: entry, active: nil, global: nil,
                                         dockGame: dock, isMetroPhone: phone), "saved")
        }
    }

    func testManualSettingsAndFileLimits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("game.cfg")
        let global = root.appendingPathComponent("bcd.cfg")
        func plan(_ text: String? = nil, preview: Bool = false) -> String? {
            Plan.settings(text, steamID: id, active: local, global: global, dockGame: id,
                          previewAllDefaults: preview, isMetroPhone: true)
        }
        let base = try XCTUnwrap(plan())
        let lines = base.components(separatedBy: "\n")
        for key in ["mip0-full = 1", "pso-lazy-libs = 1",
                    "dxmt = dxgi.forceSDR=True", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1",
                    "pool = 544", "pool-above-window = 1", "pool-page-fit = 1", "pool-split = 1",
                    "pool-split-retry = 1", "pool-low = 0", "fence-chain = 1",
                    "d3d12-refresh-client = 1", "heap-backing = 2", "async-submit = 1",
                    "async-snap = 1", "swap-mb = 1280", "swap-mode = 1", "swap-min-mb = 2",
                    "default-buffer-swap = 1", "default-buffer-swap-max-mb = 512",
                    "env.MADEIRA_SWAP_COVERAGE = blocks"] {
            XCTAssertEqual(lines.filter { $0 == key }.count, 1, key)
        }
        XCTAssertEqual(plan(base), base)
        XCTAssertFalse(base.contains("swap-mode = 2"))
        XCTAssertFalse(base.contains("pool-low = 1"))
        let manualLow = try XCTUnwrap(plan("pool-low = 1"))
        XCTAssertFalse(manualLow.contains("pool-low = 0"))
        XCTAssertFalse(manualLow.contains("pool = 544"))
        for choice in ["swap-mb = 0", "swap-mode = 2", "swap-min-kb = 64",
                       "default-buffer-swap-wire = 1", "env.MADEIRA_SWAP_COVERAGE = classic"] {
            let result = try XCTUnwrap(plan(choice))
            XCTAssertTrue(result.hasPrefix(choice))
            XCTAssertFalse(result.contains("swap-mb = 1280"))
            XCTAssertFalse(result.contains("default-buffer-swap = 1"))
            XCTAssertFalse(result.contains("env.MADEIRA_SWAP_COVERAGE = blocks"))
        }
        XCTAssertFalse(try XCTUnwrap(plan("async-submit = 0")).contains("async-snap"))
        XCTAssertFalse(try XCTUnwrap(plan("async-snap = 0")).contains("async-submit"))
        XCTAssertFalse(try XCTUnwrap(plan("heap-backing = 1")).contains("heap-backing = 2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))
        let input = "pso-lazy-libs = 0\nfence-chain = 6\nenv.MADEIRA_D3D12_REFRESH_CLIENT = 0"
        let user = "\u{FEFF}mip0-full = 0\r\ndxmt = dxgi.forceSDR=False\r\npool = 400"
        try Data(user.utf8).write(to: local)
        try Data("env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 0\n".utf8).write(to: global)
        let actual = try XCTUnwrap(plan(input))
        XCTAssertTrue(actual.hasPrefix(input))
        for denied in ["mip0-full", "pso-lazy-libs = 1", "dxmt =", "pool-", "pool =",
                       "fence-chain = 1", "d3d12-refresh-client =", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"] {
            XCTAssertFalse(actual.contains(denied), denied)
        }
        XCTAssertEqual(try Data(contentsOf: local), Data(user.utf8))
        try Data([0xFF]).write(to: global)
        XCTAssertEqual(plan(input), input)
        try FileManager.default.removeItem(at: global)
        try Data(repeating: 32, count: 65_537).write(to: local)
        XCTAssertNil(plan())
        try Data("env.DXMT_CONFIG = \npool-split-retry = 0".utf8).write(to: local)
        let kept = try XCTUnwrap(plan())
        XCTAssertFalse(kept.contains("dxmt ="))
        XCTAssertFalse(kept.contains("pool-split-retry"))
        XCTAssertTrue(kept.contains("pool = 544"))
        try Data("好".utf8).write(to: local)
        let section = "# BCD: the game's own file (game.cfg), after the lines above so it wins\n好\n"
        let exact = String(repeating: "a", count: 65_535 - section.utf8.count - base.utf8.count - 2)
        XCTAssertEqual(plan(exact), exact + "\n" + base)
        XCTAssertEqual(plan(exact + "a"), exact + "a")
        XCTAssertEqual(plan(exact + "a", preview: true), exact + "a\n" + base)
    }
}
