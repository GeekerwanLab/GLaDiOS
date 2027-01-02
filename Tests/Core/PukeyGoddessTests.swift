// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class PukeyGoddessTests: XCTestCase {
    private typealias Plan = DeckPoolLayout
    private let id = 4150720
    private let vcrt = "env.MADEIRA_VCRT_ARM64_KEY = 1"
    private let reserve = "oversize-reserve = 1"
    private let minMB = "oversize-reserve-min-mb = 32768"
    private let sparse = "oversize-reserve-sparse = 1"
    private let cage = "env.MADEIRA_CAGE_RELEASE = 2"
    private let nocopy = "env.MADEIRA_X64_IMAGE_NOCOPY = 1"
    private let finish = "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"
    private var sparseBlock: [String] { [reserve, minMB, sparse, cage] }
    private var independent: [String] { [vcrt, nocopy, finish] }
    private var defaults: String { ([vcrt] + sparseBlock + [nocopy, finish]).joined(separator: "\n") }

    private func settings(_ text: String? = nil, active: URL? = nil, global: URL? = nil,
                          preview: Bool = false) -> String? {
        Plan.settings(text, steamID: id, active: active, global: global, dockGame: id,
                      previewAllDefaults: preview)
    }

    func testOnlyMatchingRetailDockLaunch() {
        XCTAssertEqual(Plan.pukeyGoddessID, id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id))
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true))
        XCTAssertNil(Plan.launchID(id, dockGame: nil, installing: false))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false), id)
        for (profile, dock): (Int?, Int?) in [(id, nil), (nil, id), (id, 42), (42, id), (42, 42)] {
            XCTAssertFalse(Plan.usesLaunchDefaults(profile, dockGame: dock))
            XCTAssertEqual(Plan.settings("existing", steamID: profile, active: nil, global: nil,
                                         dockGame: dock), "existing")
        }
        XCTAssertEqual(settings(), defaults)
        XCTAssertEqual(settings(defaults), defaults)
    }

    func testRecoversFromLegacyAutoTunePartialReserve() {
        let legacy = [
            "oversize-reserve = 1",
            "oversize-reserve-min-mb = 32768",
            "oversize-reserve-mb = 30720",
        ].joined(separator: "\n")
        let expected = ([legacy, vcrt, sparse, cage, nocopy, finish]).joined(separator: "\n")
        XCTAssertEqual(settings(legacy), expected)
    }

    func testExplicitSparseOptOutsPreserveIndependentDefaults() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for optOut in ["oversize-reserve = 0", "oversize-reserve-sparse = 0", "oversize-reserve-virtual = 1",
                       "OVERSIZE-RESERVE = false", "oversize-reserve-sparse = no", "oversize-reserve-virtual = yes"] {
            let expected = ([optOut] + independent).joined(separator: "\n")
            XCTAssertEqual(settings(optOut), expected)
            try Data((optOut + "\r\n").utf8).write(to: file)
            XCTAssertEqual(settings(active: file), independent.joined(separator: "\n"))
            XCTAssertEqual(settings(global: file), independent.joined(separator: "\n"))
        }
    }

    func testCaseInsensitiveEnvSpacesAndLockedVariables() {
        let custom = [
            "env.  madeira_vcrt_arm64_key = 0",
            "env.MADEIRA_X64_IMAGE_NOCOPY_AUTO = 0",
            "env.MADEIRA_ENV_LOCKED = MADEIRA_CAGE_RELEASE, madeira_dock_end_after_clean_exit",
        ].joined(separator: "\n")
        let expected = [custom, reserve, minMB, sparse].joined(separator: "\n")
        XCTAssertEqual(settings(custom), expected)
    }

    func testLayerPrecedencePreservesOriginalFilesAndRejectsBadInputs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("global.cfg")

        // Active profile re-enabling oversize-reserve overrides global disable.
        let globalOff = Data("oversize-reserve = 0\n".utf8)
        let activeOn = Data("\u{feff}oversize-reserve = 1\r\nenv.MADEIRA_EC_HOOK_TRACE = 0\r\n".utf8)
        try globalOff.write(to: global)
        try activeOn.write(to: active)
        let expectedOn = [vcrt, minMB, sparse, cage, nocopy, finish].joined(separator: "\n")
        XCTAssertEqual(settings(active: active, global: global), expectedOn)
        XCTAssertEqual(try Data(contentsOf: active), activeOn)
        XCTAssertEqual(try Data(contentsOf: global), globalOff)

        // Active profile disabling oversize-reserve overrides global enable.
        let globalOn = Data("oversize-reserve = 1\n".utf8)
        let activeOff = Data("oversize-reserve = 0\n".utf8)
        try globalOn.write(to: global)
        try activeOff.write(to: active)
        XCTAssertEqual(settings(active: active, global: global), independent.joined(separator: "\n"))

        // Launch text sits between global and active profile.
        try globalOff.write(to: global)
        try Data("env.MADEIRA_EC_HOOK_TRACE = 0\n".utf8).write(to: active)
        XCTAssertEqual(settings("oversize-reserve = on", active: active, global: global),
                       (["oversize-reserve = on", vcrt, minMB, sparse, cage, nocopy, finish]).joined(separator: "\n"))

        // NUL byte, invalid UTF-8, and oversized file are rejected safely.
        XCTAssertEqual(settings("a\0b"), "a\0b")
        try Data([0xff]).write(to: global)
        XCTAssertEqual(settings("original", global: global), "original")
        try Data(repeating: 65, count: 65_537).write(to: active)
        XCTAssertNil(settings(active: active))
    }

    func testNativeReaderBudgetIsAtomic() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cfg")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = "# 酒鬼女神的酒诡"
        try Data(profile.utf8).write(to: url)
        let header = "# BCD: the game's own file (\(url.lastPathComponent)), after the lines above so it wins\n"
        let remaining = 65_535 - header.utf8.count - profile.utf8.count - defaults.utf8.count - 3
        let fit = "#" + String(repeating: "a", count: remaining - 1)
        XCTAssertEqual(settings(fit, active: url), fit + "\n" + defaults)
        XCTAssertEqual(settings(fit + "x", active: url), fit + "x")
        XCTAssertEqual(settings(fit + "x", active: url, preview: true), fit + "x\n" + defaults)
    }
}
