// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class Witcher3Tests: XCTestCase {
    typealias Plan = DeckPoolLayout
    private let id = 292030
    private let tier = "d3d12-binding-tier = 3"

    private let planes = "dxbc-static-planes = 1"
    private let sync = "d3d12-defer-compute-wait = 1"
    private let close = "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"
    private var graphics: String { [tier, planes, sync, close].joined(separator: "\n") }

    func testOnlyTheRunningSteamGameReceivesTheDX12Choice() {
        XCTAssertEqual(Plan.witcher3ID, id)
        XCTAssertTrue(Plan.usesLaunchDefaults(id, dockGame: id))
        XCTAssertEqual(Plan.launchID(id, dockGame: id, installing: false), id)
        XCTAssertNil(Plan.launchID(id, dockGame: id, installing: true))
        XCTAssertNil(Plan.launchID(id, dockGame: 1091500, installing: false))
        // REDprelauncher is shared with Cyberpunk 2077.
        let others: [(Int?, Int?)] = [(id, nil), (nil, id), (id, 1091500), (1091500, id), (1091500, 1091500)]
        for (entry, game) in others {
            XCTAssertFalse(Plan.usesLaunchDefaults(entry, dockGame: game))
            XCTAssertNil(Plan.settings(nil, steamID: entry, active: nil, global: nil, dockGame: game))
        }
        XCTAssertEqual(Plan.settings(nil, steamID: id, active: nil, global: nil, dockGame: id), graphics)
    }

    func testUserChoicesSurviveAndProfileFilesAreNotRewritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let active = dir.appendingPathComponent("witcher.cfg")
        let global = dir.appendingPathComponent("bcd.cfg")
        func settings(_ text: String? = nil, preview: Bool = false) -> String? {
            Plan.settings(text, steamID: id, active: active, global: global, dockGame: id, previewAllDefaults: preview)
        }
        let custom = "swap-mb = 3072\nswap-mode = 2"
        XCTAssertEqual(settings(custom), custom + "\n" + graphics)
        XCTAssertEqual(settings(tier), graphics)
        XCTAssertEqual(settings(graphics), graphics)
        let own = " \td3d12-binding-tier = 2\r\n"
        XCTAssertEqual(settings(own), [own, planes, sync, close].joined(separator: "\n"))
        try Data(own.utf8).write(to: active)
        XCTAssertEqual(settings(custom), [custom, planes, sync, close].joined(separator: "\n"))
        XCTAssertEqual(try Data(contentsOf: active), Data(own.utf8))
        try Data("# d3d12-binding-tier = 2\n".utf8).write(to: active)
        XCTAssertEqual(settings(), graphics)
        try Data(("\u{feff}" + own).utf8).write(to: global)
        XCTAssertEqual(settings(custom), [custom, planes, sync, close].joined(separator: "\n"))
        try Data("dxbc-static-planes = 0\n".utf8).write(to: active)
        XCTAssertEqual(settings(), [sync, close].joined(separator: "\n"))
        let keep = "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 0"
        XCTAssertEqual(settings(keep), [keep, sync].joined(separator: "\n"))
        try Data(("dxbc-static-planes = 0\n" + keep).utf8).write(to: active)
        let disabled = "d3d12-defer-compute-wait = 0"
        XCTAssertEqual(settings(disabled), disabled)
        XCTAssertEqual(settings("d3d12-defer-compute-wait ="), "d3d12-defer-compute-wait =")
        try Data([0xff]).write(to: global)
        XCTAssertEqual(settings(custom), custom)
        try FileManager.default.removeItem(at: global)
        try Data().write(to: active)
        let large = String(repeating: "界", count: 21_827)
        XCTAssertEqual(settings(large), large)
        XCTAssertEqual(settings(large, preview: true), large + "\n" + graphics)
        try FileManager.default.removeItem(at: active)
        let fits = String(repeating: "x", count: 65_535 - 2 - graphics.utf8.count)
        XCTAssertEqual(settings(fits), fits + "\n" + graphics)
        XCTAssertEqual(settings(fits + "x"), fits + "x")
        try Data([0xff]).write(to: active)
        XCTAssertEqual(settings(custom), custom)
    }
}
