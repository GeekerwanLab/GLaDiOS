// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class HorizonZeroDawnRemasteredTests: XCTestCase {
    private typealias Plan = DeckPoolLayout
    private let id = 2561580
    private let completeEdition = 1151640

    func testSteamAndDeviceMatch() {
        XCTAssertEqual(Plan.horizonZeroDawnRemasteredID, id)
        XCTAssertTrue(Plan.needsFirstPlayProfile(id, isMetroPhone: true))
        XCTAssertFalse(Plan.needsFirstPlayProfile(id, isMetroPhone: false))
        XCTAssertFalse(Plan.needsFirstPlayProfile(completeEdition, isMetroPhone: true))
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true, isMetroPhone: true))
        XCTAssertNil(Plan.launchID(id, dockGame: nil, installing: false, isMetroPhone: true))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false, isMetroPhone: true), id)
        XCTAssertEqual(Plan.launchID(id, dockGame: nil, installing: false, isMetroPhone: false), id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id, isMetroPhone: true))
        for (entry, dock, phone) in [(id, nil as Int?, true), (id, completeEdition, true),
                                     (completeEdition, id, true), (completeEdition, completeEdition, true),
                                     (id, id, false)] {
            XCTAssertFalse(Plan.usesLaunchDefaults(entry, dockGame: dock, isMetroPhone: phone))
            XCTAssertEqual(Plan.settings("saved", steamID: entry, active: nil, global: nil,
                                         dockGame: dock, isMetroPhone: phone), "saved")
        }
    }

    func testDefaultsAndAtomicOverrides() throws {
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
        for expected in ["env.MADEIRA_FEX_AVX = 1",
                         "env.MADEIRA_OPTIN_DLLS = tbs,ntdsapi",
                         "pool = 544", "pool-above-window = 1", "pool-split = 1",
                         "pool-page-fit = 1", "pool-low = 0", "pool-split-retry = 1",
                         "env.MADEIRA_X64_IMAGE_NOCOPY = 1", "env.MADEIRA_FREE_DELAY_MS = 0",
                         "mip0-full = 1", "pso-lazy-libs = 1", "heap-backing = 2",
                         "vram-mb = 2048", "vram-trim-mb = 2048",
                         "env.MADEIRA_DXGI_SRC = 1", "env.MADEIRA_DXGI_BUDGET_EVENTS = 1",
                         "swap-mb = 8192", "swap-mode = 2", "swap-min-mb = 1", "swap-images = 1",
                         "default-buffer-swap = 1", "default-buffer-swap-mb = 16",
                         "default-buffer-swap-max-mb = 0",
                         "env.MADEIRA_SWAP_MIN_KB = 64", "env.MADEIRA_SWAP_RESERVE_MAX_MB = 9216",
                         "async-submit = 1", "async-snap = 1",
                         "env.MADEIRA_FASTSYNC = 0", "env.MADEIRA_SRV_DIRECT = 2",
                         "env.MADEIRA_THREAD_QOS = Background*=user-initiated",
                         "typed-view-align = 16", "typed-view-shadow = 1", "typed-view-rgb32 = 1",
                         "rp-carry = 1", "low-graphics-tip = 1",
                         "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"] {
            XCTAssertEqual(lines.filter { $0 == expected }.count, 1, expected)
        }
        XCTAssertEqual(plan(base), base)
        XCTAssertFalse(base.contains("mempool-mb"))
        XCTAssertFalse(base.contains("pool-low = 1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.path))

        // Pool layout is atomic; pool-split-retry is independent.
        for key in ["pool", "pool-low", "pool-split", "exe-window-mb",
                    "env.BCD_WK_EARLY_MIB", "env.MADEIRA_NO_EXE_WINDOW",
                    "env.madeira_no_exe_window"] {
            let result = try XCTUnwrap(plan("\(key) = 1"))
            XCTAssertFalse(result.contains("pool = 544"), key)
            XCTAssertFalse(result.contains("pool-low = 0"), key)
            XCTAssertTrue(result.contains("async-submit = 1"), key)
        }
        let noRetry = try XCTUnwrap(plan("pool-split-retry = 0"))
        XCTAssertTrue(noRetry.contains("pool = 544"))
        XCTAssertFalse(noRetry.contains("pool-split-retry = 1"))

        // Swap and default-buffer-swap group is atomic.
        for choice in ["swap-mb = 0", "swap-mode = 1", "swap-images = 0",
                       "default-buffer-swap = 0", "default-buffer-swap-max-mb = 512",
                       "env.MADEIRA_SWAP_MIN_KB = 128", "env.MADEIRA_SWAP_RESERVE_MAX_MB = 4096"] {
            let result = try XCTUnwrap(plan(choice))
            XCTAssertTrue(result.hasPrefix(choice))
            XCTAssertFalse(result.contains("swap-mb = 8192"), choice)
            XCTAssertFalse(result.contains("default-buffer-swap = 1"), choice)
            XCTAssertFalse(result.contains("env.MADEIRA_SWAP_MIN_KB = 64"), choice)
        }

        // Async submission pair is atomic.
        XCTAssertFalse(try XCTUnwrap(plan("async-submit = 0")).contains("async-snap"))
        XCTAssertFalse(try XCTUnwrap(plan("async-snap = 0")).contains("async-submit"))

        // Typed-view policy group is atomic.
        for choice in ["typed-view-align = 64", "typed-view-exact = 1",
                       "typed-view-shadow = 0", "typed-view-unlocked = 1", "typed-view-rgb32 = 0"] {
            let result = try XCTUnwrap(plan(choice))
            XCTAssertFalse(result.contains("typed-view-align = 16"), choice)
            XCTAssertFalse(result.contains("typed-view-shadow = 1"), choice)
            XCTAssertFalse(result.contains("typed-view-rgb32 = 1"), choice)
        }

        // Sync, image nocopy, and DXGI dependencies.
        XCTAssertFalse(try XCTUnwrap(plan("inproc-sync = 1")).contains("MADEIRA_FASTSYNC"))
        XCTAssertFalse(try XCTUnwrap(plan("env.MADEIRA_X64_IMAGE_NOCOPY_AUTO = 1")).contains("MADEIRA_X64_IMAGE_NOCOPY = 1"))
        let noDxgi = try XCTUnwrap(plan("env.MADEIRA_DXGI_SRC = 0"))
        XCTAssertFalse(noDxgi.contains("MADEIRA_DXGI_SRC = 1"))
        XCTAssertFalse(noDxgi.contains("MADEIRA_DXGI_BUDGET_EVENTS"))
        let explicitDxgi = try XCTUnwrap(plan("env.MADEIRA_DXGI_SRC = 1"))
        XCTAssertTrue(explicitDxgi.contains("env.MADEIRA_DXGI_BUDGET_EVENTS = 1"))
    }

    func testFileLayersLocksAndNativeSizeLimits() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("game.cfg")
        let global = root.appendingPathComponent("bcd.cfg")
        func plan(_ text: String? = nil, preview: Bool = false) -> String? {
            Plan.settings(text, steamID: id, active: local, global: global, dockGame: id,
                          previewAllDefaults: preview, isMetroPhone: true)
        }

        // Empty opt-in DLL list, BOM/CRLF, case-insensitive keys, and env locks.
        let user = "\u{FEFF}env.MADEIRA_OPTIN_DLLS = \r\nHEAP-BACKING = 1\r\nenv.madeira_fex_avx = 2\r\n"
        try Data(user.utf8).write(to: local)
        try Data("env.MADEIRA_ENV_LOCKED = MADEIRA_THREAD_QOS, MADEIRA_SRV_DIRECT\nvram-mb = 3072\n".utf8).write(to: global)
        let merged = try XCTUnwrap(plan("rp-carry = 0"))
        XCTAssertTrue(merged.hasPrefix("rp-carry = 0"))
        for suppressed in ["env.MADEIRA_OPTIN_DLLS", "heap-backing = 2", "env.MADEIRA_FEX_AVX = 1",
                           "env.MADEIRA_THREAD_QOS", "env.MADEIRA_SRV_DIRECT",
                           "vram-mb = 2048", "rp-carry = 1"] {
            XCTAssertFalse(merged.contains(suppressed), suppressed)
        }
        XCTAssertTrue(merged.contains("async-submit = 1"))
        XCTAssertTrue(merged.contains("pso-lazy-libs = 1"))
        XCTAssertEqual(try Data(contentsOf: local), Data(user.utf8))

        // Reject NUL bytes in launch text.
        XCTAssertEqual(plan("rp-carry = 0\0"), "rp-carry = 0\0")

        // Native 65,535-byte config limit discards defaults atomically when full,
        // while previewAllDefaults still reports them.
        try Data().write(to: global)
        let header = "# BCD: the game's own file (game.cfg), after the lines above so it wins\n"
        let filler = String(repeating: "#", count: 65_500 - header.utf8.count) + "\n"
        try Data(filler.utf8).write(to: local)
        XCTAssertEqual(plan("rp-carry = 0"), "rp-carry = 0")
        XCTAssertTrue(try XCTUnwrap(plan("rp-carry = 0", preview: true)).contains("async-submit = 1"))

        // Oversized (> 65,536 B) profile returns launch text unchanged.
        try Data(repeating: 0x23, count: 65_537).write(to: local)
        XCTAssertEqual(plan("rp-carry = 0"), "rp-carry = 0")
    }
}
