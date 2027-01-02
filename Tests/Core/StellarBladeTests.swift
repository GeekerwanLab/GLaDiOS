// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import XCTest
@testable import DeckCore

final class StellarBladeTests: XCTestCase {
    private typealias Plan = DeckPoolLayout
    private let id = 3489700
    private let pool = """
    pool-split = 1
    pool-above-window = 1
    pool-page-fit = 1
    pool-split-retry = 1
    pool-low = 1
    pool-low-margin = 32
    env.MADEIRA_POOL_HEAD_RESERVE_MB = 144
    """
    private let image = "env.MADEIRA_X64_IMAGE_NOCOPY = 1"
    private let regs = "env.MADEIRA_KUSER_KEEP_REGS = 1"
    private let flush = "env.MADEIRA_ANON_STORE_FLUSH = 1"
    private let finish = "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"
    private let geometry = "dxil-gs-object-library = 1"
    private let runtime = "env.MADEIRA_OPTIN_DLLS = tbs,ntdsapi"
    private let alignment = "typed-view-align = 16"
    private var compatibility: String { [image, regs, flush, finish, geometry, runtime, alignment].joined(separator: "\n") }
    private var defaults: String { pool + "\n" + compatibility }

    private func settings(_ text: String? = nil, active: URL? = nil, global: URL? = nil,
                          preview: Bool = false) -> String? {
        Plan.settings(text, steamID: id, active: active, global: global, dockGame: id,
                      previewAllDefaults: preview)
    }

    func testOnlyMatchingRetailDockLaunch() {
        XCTAssertEqual(Plan.stellarBladeID, id)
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

    func testLayoutIsAtomicAndRetryIsIndependent() {
        for key in ["pool", "pool-page-fit", "pool-low", "pool-low-margin", "pool-split", "exe-window-mb",
                    "env.BCD_WK_EARLY_MIB", "env.MADEIRA_NO_EXE_WINDOW"] {
            let explicit = key + " = 0"
            XCTAssertEqual(settings(explicit), explicit + "\n" + compatibility)
        }
        let retry = "pool-split-retry = 0"
        XCTAssertEqual(settings(retry), retry + "\n" + defaults.replacingOccurrences(of: "pool-split-retry = 1\n", with: ""))
        for key in ["env.MADEIRA_X64_IMAGE_NOCOPY", "env.MADEIRA_X64_IMAGE_NOCOPY_AUTO"] {
            let override = key + " = 0"
            XCTAssertEqual(settings(override), [override, pool, regs, flush, finish, geometry, runtime, alignment].joined(separator: "\n"))
        }
    }

    func testExplicitCodeHeadroomSurvivesDefaultPoolSelection() {
        let key = "env.MADEIRA_POOL_HEAD_RESERVE_MB"
        let other = defaults.replacingOccurrences(of: key + " = 144\n", with: "")
        for value in ["", "48", "96", "256"] {
            let explicit = key + " = " + value
            XCTAssertEqual(settings(explicit), explicit + "\n" + other)
        }
        let custom = "pool = 512\n" + key + " = 96"
        XCTAssertEqual(settings(custom), custom + "\n" + compatibility)
    }

    func testGeometryIsIndependentOfLaunchAndExitFlags() {
        let flags = [pool, image, regs, flush, finish].joined(separator: "\n")
        XCTAssertEqual(settings(flags), [flags, geometry, runtime, alignment].joined(separator: "\n"))
        let disabled = "dxil-gs-object-library = 0"
        let explicit = [disabled, flags, runtime, alignment].joined(separator: "\n")
        XCTAssertEqual(settings(disabled), explicit)
        XCTAssertEqual(settings(explicit), explicit)
    }

    func testPlayStationRuntimeRespectsExistingLibrarySelections() throws {
        let withoutRuntime = [pool, image, regs, flush, finish, geometry, alignment].joined(separator: "\n")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for value in ["", "gameinput", "tbs,ntdsapi,evr"] {
            let line = "env.MADEIRA_OPTIN_DLLS = " + value
            XCTAssertEqual(settings(line), line + "\n" + withoutRuntime)
            try Data((line + "\r\n").utf8).write(to: file)
            XCTAssertEqual(settings(active: file), withoutRuntime)
            XCTAssertEqual(settings(global: file), withoutRuntime)
            XCTAssertEqual(settings(withoutRuntime, active: file), withoutRuntime)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), line + "\r\n")
        }
        XCTAssertEqual(settings(withoutRuntime), withoutRuntime + "\n" + runtime)
    }

    func testViewAlignmentRespectsExistingViewPolicies() throws {
        let withoutAlignment = [pool, image, regs, flush, finish, geometry, runtime].joined(separator: "\n")
        XCTAssertEqual(settings(withoutAlignment), defaults)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for option in ["typed-view-align = 64", "typed-view-exact = 0", "typed-view-unlocked = 1",
                       "typed-view-shadow = 1"] {
            XCTAssertEqual(settings(option), option + "\n" + withoutAlignment)
            try Data((option + "\r\n").utf8).write(to: file)
            XCTAssertEqual(settings(active: file), withoutAlignment)
            XCTAssertEqual(settings(global: file), withoutAlignment)
        }
    }

    func testWindowConflictIsAnIndependentWarning() {
        let common = "edition=1023-local-test\nfit=blocked\npbzFit=blocked\n"
        let head = common + "sbWindowMiB=352\n"
        func check(_ summary: String) -> DeckLaunchProfile {
            DeckLaunchProfile(summary, steamID: id)
        }
        XCTAssertTrue(DeckLaunchProfile.supported(id))
        XCTAssertEqual(check(common).image, .absent)
        XCTAssertEqual(check("sbWindowMiB=352\nsbFit=blocked\n").image, .absent)
        XCTAssertEqual(check(common + "sbWindowMiB=480\nsbFit=blocked\n").image, .absent)
        let blocked = check(head + "sbFit=blocked\nsbStack=false\n")
        XCTAssertEqual(blocked.image, .busy)
        XCTAssertTrue(blocked.caution)
        XCTAssertFalse(blocked.stackOverlap)
        XCTAssertTrue(blocked.detail.contains("352 MiB"))
        XCTAssertTrue(check(head + "sbFit=blocked\nsbStack=true\n").stackOverlap)
        let clear = check(head + "sbFit=clear\n")
        XCTAssertEqual(clear.image, .clear)
        XCTAssertFalse(clear.tested)
        XCTAssertNil(clear.message)
        XCTAssertNil(DeckLaunchProfile("edition=1023-local-test\nsbWindowMiB=352\nsbFit=blocked\n").message)
    }

    func testFilesTakePrecedenceAndStayUnchanged() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("global.cfg")
        let game = Data("\u{feff}pool-split = 0\r\nenv.MADEIRA_KUSER_KEEP_REGS = 0".utf8)
        let base = Data("# pool = 512\nenv.MADEIRA_ANON_STORE_FLUSH =\nenv.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 0\ndxil-gs-object-library = 0\n".utf8)
        try game.write(to: active)
        try base.write(to: global)
        let expected = [image, runtime, alignment].joined(separator: "\n")
        XCTAssertEqual(settings(active: active, global: global), expected)
        XCTAssertEqual(settings(image, active: active, global: global), expected)
        XCTAssertEqual(try Data(contentsOf: active), game)
        XCTAssertEqual(try Data(contentsOf: global), base)
        try Data(defaults.utf8).write(to: active)
        XCTAssertNil(settings(active: active))
        try Data([0xff]).write(to: global)
        XCTAssertEqual(settings("original", global: global), "original")
        try Data(repeating: 65, count: 65_537).write(to: active)
        XCTAssertNil(settings(active: active))
    }

    func testNativeReaderLimitIncludesProfileHeaderAndFinalLineFeed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".cfg")
        defer { try? FileManager.default.removeItem(at: url) }
        let profile = "# 剑星"
        try Data(profile.utf8).write(to: url)
        let header = "# BCD: the game's own file (\(url.lastPathComponent)), after the lines above so it wins\n"
        let remaining = 65_535 - header.utf8.count - profile.utf8.count - defaults.utf8.count - 3
        let fit = "#" + String(repeating: "a", count: remaining - 1)
        XCTAssertEqual(settings(fit, active: url), fit + "\n" + defaults)
        XCTAssertEqual(settings(fit + "x", active: url), fit + "x")
        XCTAssertEqual(settings(fit + "x", active: url, preview: true), fit + "x\n" + defaults)
    }
}
