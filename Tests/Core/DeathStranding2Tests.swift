// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class DeathStranding2Tests: XCTestCase {
    typealias Plan = DeckPoolLayout
    private let id = 3280350

    func testTargetedLaunch() {
        XCTAssertEqual(Plan.deathStranding2ID, id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id))
        XCTAssertFalse(Plan.usesLaunchDefaults(id, dockGame: nil))
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true))
        XCTAssertNil(Plan.launchID(id, dockGame: 1, installing: false))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false), id)
        for (entry, dock) in [(id, nil as Int?), (id, 42), (42, id), (42, 42)] {
            XCTAssertNil(Plan.settings(nil, steamID: entry, active: nil, global: nil, dockGame: dock, ds2Mini: true))
        }
        XCTAssertNil(Plan.settings(nil, steamID: id, active: nil, global: nil, dockGame: id))
        func supports(_ machine: String = "iPad19,1", _ mib: UInt64 = 11771,
                      memory: Bool = true, va: Bool = true) -> Bool {
            Plan.supportsDS2(machine: machine, memory: mib << 20, increasedMemory: memory, extendedVA: va)
        }
        XCTAssertTrue(supports())
        XCTAssertFalse(supports("iPad19,2"))
        XCTAssertFalse(supports("iPad19,1", 8192))
        XCTAssertFalse(supports(memory: false))
        XCTAssertFalse(supports(va: false))
    }

    func testDefaultsRespectAllLayersAndFitAsAUnit() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        func settings(_ text: String? = nil, preview: Bool = false) -> String? {
            Plan.settings(text, steamID: id, active: active, global: global,
                          dockGame: id, previewAllDefaults: preview, ds2Mini: true)
        }
        let defaults = try XCTUnwrap(settings())
        for option in ["fence-chain = 1", "typed-view-align = 4", "typed-view-shadow = 1", "typed-view-rgb32 = 1",
                       "rp-carry = 1", "env.MADEIRA_FASTSYNC = 0", "mempool-mb = 6144",
                       "swap-mb = 6144", "swap-mode = 2", "swap-min-mb = 1", "pool-split = 1"] {
            XCTAssertTrue(defaults.components(separatedBy: "\n").contains(option), option)
        }
        XCTAssertEqual(settings(defaults), defaults)
        XCTAssertTrue(defaults.contains("env.MADEIRA_SRV_DIRECT = 2"))
        let priority = "env.MADEIRA_THREAD_QOS = Background*=user-initiated"
        XCTAssertTrue(defaults.contains(priority))
        XCTAssertFalse(try XCTUnwrap(settings("env.MADEIRA_THREAD_QOS =")).contains(priority))
        XCTAssertFalse(try XCTUnwrap(settings("env.MADEIRA_ENV_LOCKED = MADEIRA_THREAD_QOS")).contains(priority))
        let manual = "inproc-sync = 1\nenv.MADEIRA_SRV_DIRECT = 0\nswap-mb = 0"
        let explicit = try XCTUnwrap(settings(manual))
        XCTAssertTrue(explicit.hasPrefix(manual + "\n"))
        XCTAssertFalse(explicit.contains("MADEIRA_FASTSYNC"))
        XCTAssertFalse(explicit.contains("MADEIRA_SRV_DIRECT = 2"))
        XCTAssertFalse(explicit.contains("swap-mode"))
        XCTAssertEqual(settings("# broken\0"), "# broken\0")
        let limit = String(repeating: "#", count: 65_535 - defaults.utf8.count - 2)
        XCTAssertEqual(settings(limit), limit + "\n" + defaults)
        XCTAssertEqual(settings(limit + "a"), limit + "a")
        XCTAssertEqual(settings(limit + "a", preview: true), limit + "a\n" + defaults)
        try Data("mempool-mb = 0\r\nenv. MADEIRA_FASTSYNC =\r\nfence-chain = 6\n".utf8).write(to: global)
        let profile = "pool = 512\nswap-min-kb = 16\ntyped-view-align =\nenv.MADEIRA_ENV_LOCKED = MADEIRA_X64_IMAGE_NOCOPY"
        try Data(profile.utf8).write(to: active)
        let launch = "rp-carry = 0\nasync-submit ="
        let merged = try XCTUnwrap(settings(launch))
        XCTAssertTrue(merged.hasPrefix(launch + "\n"))
        for key in ["pool-", "mempool-", "fence-chain", "MADEIRA_FASTSYNC", "typed-view-align", "swap-",
                    "MADEIRA_X64_IMAGE_NOCOPY", "rp-carry = 1", "async-submit = 1"] {
            XCTAssertFalse(merged.contains(key), key)
        }
        XCTAssertTrue(merged.contains("vram-mb = 4096"))
        XCTAssertEqual(try String(contentsOf: active, encoding: .utf8), profile)
        try Data([0xff]).write(to: active)
        XCTAssertEqual(settings(launch), launch)
    }
}
