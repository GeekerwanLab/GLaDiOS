import XCTest
@testable import DeckCore

final class PoolLayoutTests: XCTestCase {
    typealias Plan = DeckPoolLayout

    func testDockDefaultsStayWithTheSelectedGame() throws {
        let markers = [(Plan.gtaEnhancedID, "env.MADEIRA_THREAD_STACK_SPILL = 1"),
                       (Plan.kingdomComeID, "d3d12-motion-tiles = 1"),
                       (Plan.phantomID, "d3d12-pfv-1a = 0")]
        let input = "env.MADEIRA_SC_PA_POOLS = 2"
        let launches: [Int?] = markers.map { $0.0 } + [nil, 271590, 1174180]
        for (id, _) in markers {
            for dock in launches {
                let matched = id == dock
                XCTAssertEqual(Plan.launchID(id, dockGame: dock, installing: false), matched ? id : nil)
                XCTAssertNil(Plan.launchID(id, dockGame: dock, installing: true))
                XCTAssertEqual(Plan.usesLaunchDefaults(id, dockGame: dock), matched)
                let result = try XCTUnwrap(Plan.settings(input, steamID: id, active: nil, global: nil, dockGame: dock))
                if !matched { XCTAssertEqual(result, input) }
                for (owner, marker) in markers {
                    XCTAssertEqual(result.contains(marker), matched && owner == id, "\(id) / \(marker)")
                }
            }
        }
    }

    func testDockOverridesDoNotFollowThePreviousGame() throws {
        let markers = [(Plan.stellarBladeID, "env.MADEIRA_POOL_HEAD_RESERVE_MB = 144"),
                       (Plan.witcher3ID, "dxbc-static-planes = 1"),
                       (Plan.metroExodusID, "dxmt = dxgi.forceSDR=True"),
                       (Plan.horizonZeroDawnRemasteredID, "env.MADEIRA_FEX_AVX = 1"),
                       (Plan.kingdomComeID, "d3d12-motion-tiles = 1"),
                       (Plan.phantomID, "d3d12-pfv-1a = 0"),
                       (Plan.gtaEnhancedID, "env.MADEIRA_THREAD_STACK_SPILL = 1")]
        let phoneOnly: Set<Int> = [Plan.metroExodusID, Plan.horizonZeroDawnRemasteredID]
        let ids: [Int?] = markers.map { $0.0 } + [nil, 394360, 1328660, 227300, 1151640]
        let input = "env.MADEIRA_SC_PA_POOLS = 2"
        for phone in [false, true] {
            for (id, _) in markers {
                for dock in ids {
                    let values = try XCTUnwrap(Plan.settings(input, steamID: id, active: nil, global: nil,
                                                            dockGame: dock, isMetroPhone: phone))
                    let matches = id == dock && (!phoneOnly.contains(id) || phone)
                    if !matches { XCTAssertEqual(values, input) }
                    for (owner, marker) in markers {
                        XCTAssertEqual(values.contains(marker), matches && id == owner, "\(id) / \(marker)")
                    }
                }
            }
        }
    }

    func testGTAEnhancedKeepsLowerCodeSpaceOnlyForTheTwoRunSteamLayout() {
        let game = 3240220, m: UInt = 1 << 20, upper: UInt = 0x148000000
        let measured: [(UInt, UInt)] = [(0x119000000, 624*m), (upper, 608*m)]
        func choose(_ runs: [(UInt, UInt)], id: Int? = 3240220, request: Int = 896,
                    single: Int = 624, base: UInt = 0x148000000, size: UInt = 608) -> Int? {
            Plan.gtaUpperRun(steamID: id, requested: request << 20, single: single << 20,
                             earlyBase: base, earlySize: size*m, runs: runs)
        }
        XCTAssertEqual(Plan.launchID(game, dockGame: game, installing: false), game)
        XCTAssertNil(Plan.launchID(game, dockGame: game, installing: true))
        XCTAssertNil(Plan.launchID(game, dockGame: nil, installing: false))
        XCTAssertNil(Plan.launchID(game, dockGame: 271590, installing: false))
        XCTAssertEqual(choose(measured), 608 << 20)
        XCTAssertEqual(choose([measured[0], (upper, 608*m + 16384)]), 608 << 20)
        for id: Int? in [nil, 271590, 1174180, 4115450, 1771300] { XCTAssertNil(choose(measured, id: id)) }
        XCTAssertNil(choose(measured, request: 768))
        XCTAssertNil(choose(measured, single: 608))
        XCTAssertNil(choose(measured, base: upper + m))
        XCTAssertNil(choose(measured, size: 592))
        XCTAssertNil(choose([]))
        XCTAssertNil(choose([measured[0]]))
        XCTAssertNil(choose([measured[0], (upper, 608*m - 16384)]))
        XCTAssertNil(choose([measured[0], (upper, 624*m)]))
        XCTAssertNil(choose([measured[0], (upper + 16384, 608*m)]))
        XCTAssertNil(choose([(0x119004000, 624*m - 16384), measured[1]]))
        XCTAssertNil(choose(measured + [(0x174fc0000, 176*m)]))
        XCTAssertNil(choose(measured.reversed()))
    }

    func testGTAEnhancedDefaultsRequireTheGameAndSocialClubLayout() {
        let game = Plan.gtaEnhancedID, text = "env.MADEIRA_SC_PA_POOLS = 2"
        func settings(_ app: Int?, _ dock: Int?, _ input: String? = nil) -> String? {
            Plan.settings(input, steamID: app, active: nil, global: nil, dockGame: dock)
        }
        XCTAssertTrue(Plan.usesLaunchDefaults(game, dockGame: game))
        XCTAssertTrue(Plan.usesLaunchDefaults(2358720, dockGame: nil))
        XCTAssertTrue(Plan.usesLaunchDefaults(Plan.phantomID, dockGame: Plan.phantomID))
        XCTAssertFalse(Plan.usesLaunchDefaults(Plan.phantomID, dockGame: nil))
        for other: Int? in [nil, 271590, 1174180] {
            XCTAssertFalse(Plan.usesLaunchDefaults(other, dockGame: other))
            XCTAssertFalse(Plan.usesLaunchDefaults(game, dockGame: other))
            XCTAssertEqual(settings(game, other, text), text)
            XCTAssertEqual(settings(other, game, text), text)
            XCTAssertEqual(settings(other, other, text), text)
        }
        XCTAssertNil(settings(game, game))
        for config in ["", "env.MADEIRA_SC_PA_POOLS = 20", text + "\nenv.MADEIRA_SC_PA_POOLS = 1"] {
            XCTAssertEqual(settings(game, game, config), config)
        }
        let expected = text + "\nenv.MADEIRA_THREAD_STACK_SPILL = 1\npool-window-cut = 1"
        XCTAssertEqual(settings(game, game, text), expected)
        XCTAssertEqual(settings(game, game, expected), expected)
    }

    func testGTAEnhancedHonorsAutoTuneAndUserChoicesWithoutWritingAProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let game = Plan.gtaEnhancedID, active = folder.appendingPathComponent("active.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        let layout = "env.MADEIRA_SC_PA_POOLS = 2"
        let spill = "env.MADEIRA_THREAD_STACK_SPILL = 1", cut = "pool-window-cut = 1"
        func settings(_ launch: String? = nil) -> String? {
            Plan.settings(launch, steamID: game, active: active, global: global, dockGame: game)
        }
        try Data(layout.utf8).write(to: global)
        XCTAssertEqual(settings(), spill + "\n" + cut)
        XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
        try Data((layout + "\n" + spill).utf8).write(to: active)
        XCTAssertEqual(settings(), cut)
        XCTAssertEqual(settings("pool-window-cut = 0"), "pool-window-cut = 0")
        XCTAssertEqual(try Data(contentsOf: active), Data((layout + "\n" + spill).utf8))
        for explicit in ["env.MADEIRA_NO_EXE_WINDOW = 1", "pool-window-cut =", "exe-window-mb = 512"] {
            XCTAssertEqual(settings(explicit), explicit)
        }
        try Data("pool-window-cut = 0".utf8).write(to: global)
        try Data((layout + "\nenv.MADEIRA_THREAD_STACK_SPILL = 0").utf8).write(to: active)
        XCTAssertNil(settings())
        XCTAssertEqual(settings("other = 1"), "other = 1")
        try Data("env.MADEIRA_THREAD_STACK_SPILL = 0".utf8).write(to: global)
        try Data(layout.utf8).write(to: active)
        XCTAssertEqual(settings(), cut)
        try Data("env.MADEIRA_SC_PA_POOLS = 0".utf8).write(to: active)
        XCTAssertEqual(settings(layout), layout)
        try Data([0xff]).write(to: active)
        XCTAssertEqual(settings(layout), layout)
    }

    func testGTAEnhancedPreflightCountsBothOptionsAndProtectsTrailingProfile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("银行-\(UUID()).cfg")
        defer { try? FileManager.default.removeItem(at: file) }
        let game = Plan.gtaEnhancedID
        let header = "# BCD: the game's own file (\(file.lastPathComponent)), after the lines above so it wins\n"
        let profile = "env.MADEIRA_SC_PA_POOLS = 2\nother = 选项"
        try Data(profile.utf8).write(to: file)
        let spill = "env.MADEIRA_THREAD_STACK_SPILL = 1", cut = "pool-window-cut = 1"
        let full = "\n" + spill + "\n" + cut
        let room = 65_535 - (full + "\n" + header + profile + "\n").utf8.count
        for (overflow, suffix) in [(0, full), (1, "\n" + spill), (cut.utf8.count + 2, "\n" + cut), (full.utf8.count, "")] {
            let text = String(repeating: "#", count: room + overflow)
            func plan(_ preview: Bool) -> String? {
                Plan.settings(text, steamID: game, active: file, global: nil, dockGame: game,
                              previewAllDefaults: preview)
            }
            XCTAssertEqual(plan(false), text + suffix)
            XCTAssertEqual(plan(true), text + full)
        }
        XCTAssertEqual(try Data(contentsOf: file), Data(profile.utf8))
    }

    func testMacImageMustFitInOneMeasuredRun() {
        let m: UInt = 1 << 20, base: UInt = 0x148000000
        func needs(_ runs: [(UInt, UInt)], _ size: UInt = 336, request: Int = 414,
                   start: UInt = 0x148000000) -> Bool {
            Plan.needsMacWindow(requested: request << 20, earlyBase: start, earlySize: size*m, runs: runs)
        }
        // On iPad the stack separated these two runs. The second is not contiguous.
        let actual = [(base, 336*m), (0x175000000, 176*m)]
        XCTAssertTrue(needs(actual))
        XCTAssertTrue(needs([(base, 286*m)]))
        XCTAssertFalse(needs([(base, 286*m - 1)]))
        XCTAssertFalse(needs([(base + 16384, 336*m)]))
        XCTAssertFalse(needs([(base, 336*m), (0x180000000, 414*m)]))
        XCTAssertFalse(needs([(base, 336*m), (base + m, m)]))
        XCTAssertFalse(needs([(base - m, m), (base, 336*m)]))
        XCTAssertFalse(needs(actual.reversed()))
        XCTAssertFalse(needs(actual, 272))
        XCTAssertFalse(needs(actual, 335))
        XCTAssertFalse(needs(actual, start: base - m))
        XCTAssertFalse(needs(actual, request: 0))
        XCTAssertFalse(needs(actual, request: 336))
        XCTAssertFalse(needs(actual, request: 513))
        XCTAssertFalse(needs([(base, UInt.max)]))
        XCTAssertFalse(needs([(base, 336*m), (UInt.max, 1)]))
    }

    #if canImport(Darwin)
    func testOnlyExactNoAccessReservationIsEligible() {
        var base: vm_address_t = 0
        let size = vm_size_t(128 << 20)
        let task = mach_task_self_
        guard vm_allocate(task, &base, size, VM_FLAGS_ANYWHERE) == KERN_SUCCESS else {
            return XCTFail("Could not make temporary test reservation")
        }
        defer { XCTAssertEqual(vm_deallocate(task, base, size), KERN_SUCCESS) }
        XCTAssertFalse(Plan.isPrivateReservation(base: base, size: size))
        XCTAssertEqual(vm_protect(task, base, size, 0, VM_PROT_NONE), KERN_SUCCESS)
        XCTAssertTrue(Plan.isPrivateReservation(base: base, size: size))
        XCTAssertFalse(Plan.isPrivateReservation(base: base, size: size / 2))
        XCTAssertFalse(Plan.isPrivateReservation(base: base + size / 2, size: size / 2))
        XCTAssertEqual(vm_protect(task, base, size / 2, 0, VM_PROT_READ), KERN_SUCCESS)
        XCTAssertFalse(Plan.isPrivateReservation(base: base, size: size))
    }
    #endif

    func testPhantomCanKeepTheLargerBlockAfterTheStack() {
        let m: UInt = 1 << 20
        let start = 480 * m, end = 1024 * m
        func useTail(_ runs: [(UInt, UInt)]) -> Bool {
            Plan.phantomLargeTail(above: start, ceiling: end, runs: runs)
        }
        let original = [(start, 240*m), (end - 280*m, 280*m)]
        XCTAssertTrue(useTail(original))
        XCTAssertTrue(useTail([(start, 176*m), (end - 272*m, 272*m)]))
        XCTAssertFalse(useTail([(start, 176*m - 16384), (end - 272*m, 272*m)]))
        XCTAssertFalse(useTail([(start, 176*m), (end - 272*m, 272*m - 16384)]))
        XCTAssertFalse(useTail([(start, 240*m), (start+200*m, 280*m)]))
        XCTAssertFalse(useTail([(start + 16384, 240*m), (end - 280*m, 280*m)]))
        XCTAssertFalse(useTail([(start, 240*m), (end - 280*m, UInt.max)]))
        XCTAssertFalse(useTail(original.reversed()))
        XCTAssertFalse(Plan.phantomLargeTail(above: start, ceiling: end+16384, runs: original))
        XCTAssertEqual(Plan.phantomTail(lead: 272, following: 252), 176)
        XCTAssertEqual(Plan.phantomTail(lead: 240, following: 280), 272)
        XCTAssertNil(Plan.phantomTail(lead: 256, following: 252))
        for lead in 128...384 {
            for suffix in 128...320 where lead + suffix < 544 {
                let actual = useTail([(start, UInt(lead)*m), (end - UInt(suffix)*m, UInt(suffix)*m)])
                XCTAssertEqual(actual, (176..<272).contains(lead) && suffix >= 272)
            }
        }
    }

    func testPhantomTieBreakDoesNotApplyToStandaloneOrInstallerLaunches() {
        let app = 4115450
        XCTAssertEqual(Plan.launchID(app, dockGame: app, installing: false), app)
        XCTAssertNil(Plan.launchID(app, dockGame: app, installing: true))
        XCTAssertNil(Plan.launchID(app, dockGame: nil, installing: false))
        XCTAssertNil(Plan.launchID(app, dockGame: 2358720, installing: false))
        XCTAssertNil(Plan.launchID(nil, dockGame: app, installing: false))
        XCTAssertEqual(Plan.launchID(2358720, dockGame: nil, installing: false), 2358720)
    }

    func testPhantomNeedsTheWholeMeasuredPool() {
        func choose(id: Int? = 4115450, window: UInt = 480, target: Int = 448,
                    fit: UInt = 448, below: Bool = true) -> Bool {
            Plan.preferUpperPair(steamID: id, imageBytes: window << 20,
                                 requested: target << 20, single: fit << 20, below: below)
        }
        XCTAssertTrue(choose())
        XCTAssertFalse(choose(id: nil))
        XCTAssertFalse(choose(id: 2358720))
        XCTAssertFalse(choose(window: 128))
        XCTAssertFalse(choose(window: 464))
        XCTAssertFalse(choose(window: 496))
        XCTAssertFalse(choose(target: 272, fit: 272))
        XCTAssertFalse(choose(fit: 447))
        XCTAssertFalse(choose(below: false))
    }

    func testPhantomHitEffectsUseExactViewsUnlessOverridden() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        func launch(_ text: String = "", id: Int? = Plan.phantomID, dock: Int? = Plan.phantomID) -> String {
            Plan.settings(text, steamID: id, active: active, global: global, dockGame: dock) ?? ""
        }
        let option = "typed-view-exact = 1"
        let first = launch("bcd-fx-mode = off")
        XCTAssertTrue(first.split(separator: "\n").contains(Substring(option)))
        XCTAssertFalse(first.contains("view-census"))
        XCTAssertEqual(launch(first), first)
        XCTAssertTrue(launch("# typed-view-exact = 0").contains(option))
        XCTAssertFalse(launch(dock: nil).contains(option))
        XCTAssertFalse(launch(id: 42, dock: 42).contains(option))
        for key in ["typed-view-exact", "typed-view-align", "typed-view-shadow", "typed-view-unlocked"] {
            for value in ["0", "1", "16", ""] {
                let explicit = key + "=" + value
                XCTAssertFalse(launch(explicit).contains(option))
                for file in [active, global] {
                    let data = Data(("\u{feff}" + explicit).utf8)
                    try data.write(to: file)
                    XCTAssertFalse(launch().contains(option))
                    XCTAssertEqual(try Data(contentsOf: file), data)
                    try Data().write(to: file)
                }
            }
        }
    }

    func testPhantomXeSSBindingsRequireAnActiveXeSSPlan() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        let plan = "bcd-fx-plan = 956,440,1434,660,2868,1320\n"
        let xess = plan + "bcd-fx-backend = xess"
        func launch(_ text: String, id: Int? = Plan.phantomID, dock: Int? = Plan.phantomID) -> String {
            Plan.settings(text, steamID: id, active: active, global: global, dockGame: dock) ?? ""
        }
        let applied = launch(xess)
        XCTAssertTrue(applied.contains("xess-psv = 1"))
        XCTAssertEqual(launch(applied), applied)
        XCTAssertEqual(launch(xess, dock: nil), xess)
        XCTAssertEqual(launch(xess, id: 42, dock: 42), xess)
        let dual = plan + "bcd-fx-backend = dual"
        let automatic = launch(dual)
        XCTAssertTrue(automatic.contains("xess-psv = 1"))
        XCTAssertTrue(automatic.contains("bcd-fx-backend = dual"))
        XCTAssertEqual(launch(automatic), automatic)
        XCTAssertEqual(launch(dual, dock: nil), dual)
        XCTAssertEqual(launch(dual, id: 42, dock: 42), dual)
        XCTAssertFalse(launch(dual + "\nbcd-fx-plan = invalid").contains("xess-psv"))
        XCTAssertFalse(launch(dual + "\nxess-psv = 0").contains("xess-psv = 1"))
        for backend in ["ngx", "native", "off", ""] {
            XCTAssertFalse(launch(xess + "\nbcd-fx-backend = " + backend).contains("xess-psv"))
        }
        XCTAssertFalse(launch("bcd-fx-source = xess").contains("xess-psv"))
        XCTAssertFalse(launch("bcd-fx-backend = xess").contains("xess-psv"))
        XCTAssertFalse(launch(xess + "\nbcd-fx-plan = ").contains("xess-psv"))
        XCTAssertTrue(launch(xess + "\n# xess-psv = 0").contains("xess-psv = 1"))
        XCTAssertFalse(launch(xess + "\nxess-psv=0").contains("xess-psv = 1"))
        for file in [active, global] {
            for value in ["0", "1", ""] {
                try Data(("\u{feff}xess-psv = " + value).utf8).write(to: file)
                XCTAssertFalse(launch(xess).contains("xess-psv"))
                XCTAssertFalse(launch(dual).contains("xess-psv"))
            }
            try Data().write(to: file)
        }
        XCTAssertFalse(launch(xess + "\nbcd-fx-mode = off").contains("xess-psv"))
        for override in ["bcd-fx-mode = off", "bcd-fx-backend = ngx", "bcd-fx-plan = disabled"] {
            try Data(override.utf8).write(to: active)
            XCTAssertFalse(launch(xess).contains("xess-psv"))
            XCTAssertFalse(launch(dual).contains("xess-psv"))
        }
    }

    func testPhantomXeSSIgnoresInvalidPlans() {
        let good = "956,440,1434,660,2868,1320"
        func output(_ value: String, extra: String = "") -> String {
            let lines = "bcd-fx-backend = xess\nbcd-fx-plan = " + value + extra
            return Plan.settings(lines, steamID: Plan.phantomID, active: nil, global: nil,
                                 dockGame: Plan.phantomID) ?? ""
        }
        for plan in ["disabled", "1,2,3", "0,0,0,0,0,0", "640,360,2000,1000,3000,1500",
                     "255,160,510,320,1020,640", "256,159,512,318,1024,636", "3000,3000,5000,5000,8193,8192",
                     "640,360,639,360,1200,720", "640,360,960,540,960,539", "00640,360,960,540,1920,1080",
                     "640,360,960,540,2000,1080", "a,b,c,d,e,f", good + "x", "640,360,,540,1920,1080"] {
            XCTAssertFalse(output(plan).contains("xess-psv"), plan)
        }
        XCTAssertFalse(output(good, extra: "\nbcd-fx-plan = invalid").contains("xess-psv"))
        XCTAssertTrue(output("invalid", extra: "\nbcd-fx-plan = " + good).contains("xess-psv = 1"))
        XCTAssertTrue(output("256,160,512,320,1024,640").contains("xess-psv = 1"))
        XCTAssertTrue(output("2048,2048,4096,4096,8192,8192").contains("xess-psv = 1"))
        XCTAssertTrue(output("invalid", extra: "\nxess-psv = 0").contains("xess-psv = 0"))
    }

    func testPhantomXeSSPreservesLastNativeSetting() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = folder.appendingPathComponent("0123456789abcdef.cfg")
        let tail = "rt-compress-ext = 0\n"
        let plan = "\nbcd-fx-plan = 956,440,1434,660,2868,1320\nbcd-fx-backend = xess"
        let header = "# BCD: the game's own file (\(profile.lastPathComponent)), after the lines above so it wins\n"
        func padding(_ count: Int) -> String {
            let line = "# 临时配置测试\n"
            let block = String(repeating: line, count: count / line.utf8.count)
            let rest = count - block.utf8.count
            return block + (rest == 0 ? "" : String(repeating: "#", count: rest - 1) + "\n")
        }
        for (prefix, length) in [(0, 64_913), (33_000, 31_913), (0, 64_930), (33_000, 31_930)] {
            let source = padding(length - tail.utf8.count) + tail
            try Data(source.utf8).write(to: profile)
            let lines = try XCTUnwrap(Plan.settings(padding(prefix) + plan, steamID: Plan.phantomID,
                                                     active: profile, global: nil, dockGame: Plan.phantomID))
            let file = lines + "\n" + header + source
            XCTAssertTrue(file.utf8.prefix(65_535).suffix(tail.utf8.count).elementsEqual(tail.utf8))
            XCTAssertEqual(try Data(contentsOf: profile), Data(source.utf8))
        }
    }

    func testPhantomDefaultsShareTheLastBytesOfAMergedProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("竹林.cfg")
        let plan = "bcd-fx-plan = 956,440,1434,660,2868,1320\nbcd-fx-backend = xess"
        func settings() throws -> String {
            try XCTUnwrap(Plan.settings(plan, steamID: Plan.phantomID, active: file,
                                        global: nil, dockGame: Plan.phantomID))
        }
        let complete = try settings()
        let header = "# BCD: the game's own file (\(file.lastPathComponent)), after the lines above so it wins\n"
        let tail = "\nrt-compress-ext = 0"
        // Place the decoded profile at the same boundary whether the writer keeps the BOM or not.
        try Data(("\u{feff}" + tail).utf8).write(to: file)
        let decodedTail = try String(contentsOf: file, encoding: .utf8)
        let available = 65_535 - (complete + "\n" + header + decodedTail + "\n").utf8.count
        // PFV, PSV and exact views take 17, 13 and 21 bytes including their LFs.
        for (extra, pfv, psv, exact) in [(0, true, true, true), (1, true, true, false),
                                         (21, true, true, false), (22, true, false, false),
                                         (34, true, false, false), (35, false, true, false),
                                         (38, false, true, false), (39, false, false, false)] {
            let profile = String(repeating: "#", count: available + extra) + tail
            try Data(("\u{feff}" + profile).utf8).write(to: file)
            let text = try settings()
            XCTAssertEqual(text.contains("d3d12-pfv-1a = 0"), pfv)
            XCTAssertEqual(text.contains("xess-psv = 1"), psv)
            XCTAssertEqual(text.contains("typed-view-exact = 1"), exact)
            let decoded = try String(contentsOf: file, encoding: .utf8)
            let bytes = (text + "\n" + header + decoded + "\n").utf8.count
            XCTAssertEqual(bytes, 65_535 + extra - (pfv ? 0 : 17) - (psv ? 0 : 13) - (exact ? 0 : 21))
            XCTAssertLessThanOrEqual(bytes, 65_535)
        }
    }

    func testPhantomOnlyForTheGameAndKeepsUserSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        let text = "metalfx-upscale = 1.5\nenv.MADEIRA_ANON_STORE_FLUSH = 0"
        func launch(_ id: Int? = 4115450, dock: Int? = 4115450) -> String? {
            Plan.settings(text, steamID: id, active: active, global: global, dockGame: dock)
        }
        XCTAssertEqual(launch(dock: nil), text)
        XCTAssertEqual(launch(dock: 1044620), text)
        XCTAssertEqual(launch(nil), text)
        XCTAssertEqual(launch(1044620), text)
        let standard = try XCTUnwrap(launch())
        XCTAssertTrue(standard.hasPrefix(text + "\n"))
        XCTAssertTrue(standard.contains("pool-split-retry = 1"))
        let tuned = try XCTUnwrap(Plan.settings("pool-split-retry = 1", steamID: 4115450,
                                                active: active, global: global, dockGame: 4115450))
        XCTAssertTrue(tuned.contains("pool = 448\n") && tuned.contains("pool-low = 1"))
        XCTAssertEqual(tuned.components(separatedBy:"pool-split-retry").count, 2)
        try Data("pool-split-retry = 0".utf8).write(to:active)
        let optOut = try XCTUnwrap(launch())
        XCTAssertFalse(optOut.contains("pool-split-retry"))
        XCTAssertTrue(optOut.contains("pool-low = 1"))
        try FileManager.default.removeItem(at:active)
        XCTAssertTrue(standard.contains("pool = 448\n"))
        XCTAssertTrue(standard.contains("pool-low-margin = 32"))
        XCTAssertTrue(standard.contains("pool-above-window = 1"))
        XCTAssertTrue(standard.contains("dxil-gs-object-library = 1"))
        XCTAssertTrue(standard.contains("env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT = 1"))
        XCTAssertFalse(standard.contains("env.MADEIRA_ANON_STORE_FLUSH = 1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
        try Data("\u{feff}pool = 640\nenv.MADEIRA_VCRT_ARM64_KEY = ".utf8).write(to: active)
        try Data("env.MADEIRA_KUSER_KEEP_REGS=0".utf8).write(to: global)
        let custom = try XCTUnwrap(launch())
        for key in ["pool", "MADEIRA_VCRT_ARM64_KEY", "MADEIRA_KUSER_KEEP_REGS", "MADEIRA_POOL_"] {
            XCTAssertFalse(custom.contains(key))
        }
        try Data([0xff]).write(to: active)
        XCTAssertEqual(launch(), text)
        try Data("# pool = 896".utf8).write(to: active)
        try Data("pool-split = 0".utf8).write(to: global)
        XCTAssertFalse(try XCTUnwrap(launch()).contains("pool = "))
        XCTAssertTrue(try XCTUnwrap(launch()).contains("dxil-gs-object-library = 1"))
        try Data(repeating: 0x41, count: 65537).write(to: global)
        XCTAssertEqual(launch(), text)
    }

    func testPhantomSessionDefaultsRespectAllSettingSources() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let active = folder.appendingPathComponent("game.cfg")
        let global = folder.appendingPathComponent("bcd.cfg")
        func launch(_ text: String? = nil) -> String {
            Plan.settings(text, steamID: Plan.phantomID, active: active, global: global,
                          dockGame: Plan.phantomID) ?? ""
        }
        let initial = launch()
        XCTAssertEqual(launch(initial), initial)
        try Data().write(to: active)
        try Data().write(to: global)
        XCTAssertEqual(launch(), initial)
        let pfv = "d3d12-pfv-1a"
        XCTAssertTrue(initial.split(separator: "\n").contains("d3d12-pfv-1a = 0"))
        XCTAssertFalse(initial.contains("rt-compress-ext"))
        XCTAssertTrue(launch("# d3d12-pfv-1a = 1").contains("d3d12-pfv-1a = 0"))
        for key in [pfv, "env.MADEIRA_D3D12_PFV_1A"] {
            for value in ["0", "1", ""] {
                let explicit = key + "=" + value
                XCTAssertFalse(launch(explicit).contains("d3d12-pfv-1a = 0"))
                try Data(("\u{feff}" + explicit).utf8).write(to: active)
                XCTAssertFalse(launch().contains(pfv))
                try Data().write(to: active)
                try Data(explicit.utf8).write(to: global)
                XCTAssertFalse(launch().contains(pfv))
                try Data().write(to: global)
            }
        }
        XCTAssertTrue(initial.contains("query-timestamps = 2"))
        XCTAssertFalse(launch("query-timestamps = 0").contains("query-timestamps = 2"))
        try Data("query-timestamps=1".utf8).write(to: active)
        XCTAssertFalse(launch().contains("query-timestamps"))
        try Data("pool=512".utf8).write(to: active)
        XCTAssertTrue(launch().contains("query-timestamps = 2"))
        try Data("query-timestamps = ".utf8).write(to: global)
        XCTAssertFalse(launch().contains("query-timestamps"))
        try Data().write(to: active)
        try Data().write(to: global)
        XCTAssertTrue(Plan.permitsDefaults(active))
        XCTAssertFalse(Plan.permitsDefaults(folder))
        for key in ["dxil-gs-object-library", "pso-lazy-libs", "env.MADEIRA_DOCK_END_AFTER_CLEAN_EXIT"] {
            XCTAssertTrue(launch("# " + key + " = 0").contains(key + " = 1"))
            XCTAssertFalse(launch(key + " = 0").contains(key + " = 1"))
            try Data(("\u{feff}" + key + "=0").utf8).write(to: active)
            XCTAssertFalse(launch().contains(key))
            try Data().write(to: active)
            try Data((key + " = ").utf8).write(to: global)
            XCTAssertFalse(launch().contains(key))
            XCTAssertTrue(launch().contains("pool = 448"))
            try Data().write(to: global)
        }
    }

    func testPhantomLightingDefaultDoesNotDisplaceTrailingProfileKey() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let profile = folder.appendingPathComponent("0123456789abcdef.cfg")
        let tail = "rt-compress-ext = 0\n"
        func comments(_ count: Int) -> String {
            let line = "# 保留原配置\n"
            let lines = String(repeating: line, count: count / line.utf8.count)
            let spare = count - lines.utf8.count
            return lines + (spare == 0 ? "" : String(repeating: "#", count: spare - 1) + "\n")
        }
        for (launchBytes, profileBytes) in [(0, 64_990), (33_000, 31_989)] {
            let text = launchBytes == 0 ? nil : comments(launchBytes)
            let user = comments(profileBytes - tail.utf8.count) + tail
            XCTAssertEqual(user.utf8.count, profileBytes)
            try Data(user.utf8).write(to: profile)
            let lines = Plan.settings(text, steamID: Plan.phantomID, active: profile, global: nil,
                                      dockGame: Plan.phantomID) ?? ""
            // Mirror MadeiraConfig.applyGame's separator. The native reader reserves
            // one byte of its 64 KiB buffer for the terminating NUL.
            let header = "# BCD: the game's own file (\(profile.lastPathComponent)), after the lines above so it wins\n"
            let merged = lines.isEmpty ? user : lines + "\n" + header + user
            XCTAssertTrue(merged.utf8.prefix(65_535).suffix(tail.utf8.count).elementsEqual(tail.utf8))
            XCTAssertEqual(try Data(contentsOf: profile), Data(user.utf8))
        }
    }

    func testNearMissDoesNotCount() {
        for window in [0, 128, 688, 704, 707, 709] {
            XCTAssertNil(Plan.upper(held: window, extra: 44, top: 320, allowPair: true))
        }
        XCTAssertEqual(Plan.upper(held: 708, extra: 44, top: 280, allowPair: true), 280)
        XCTAssertEqual(Plan.upper(held: 708, extra: 28, top: 252, allowPair: true), 252)
        XCTAssertNil(Plan.upper(held: 708, extra: 28, top: 251, allowPair: true))
        XCTAssertNil(Plan.upper(held: 708, extra: 27, top: 279, allowPair: true))
        XCTAssertNil(Plan.upper(held: 708, extra: 44, top: 270, allowPair: false))
    }

    func testPairRequiresTwoFreshDisjointRuns() {
        let m: UInt = 1 << 20
        let start = 708*m, limit = 1024*m
        func fits(_ runs: [(UInt,UInt)]) -> Bool {
            Plan.pair(above: start, ceiling: limit, runs: runs)
        }
        let good = [(start,28*m),(772*m,252*m)]
        XCTAssertTrue(fits(good))
        XCTAssertFalse(fits(good.reversed()))
        XCTAssertFalse(fits([(start,28*m-16384),(772*m,252*m)]))
        XCTAssertFalse(fits([(start,28*m),(772*m,252*m-16384)]))
        XCTAssertFalse(fits([(start,28*m),(772*m,252*m+16384)]))
        XCTAssertFalse(fits([(start+16384,28*m),(772*m,252*m)]))
        XCTAssertFalse(fits([(start,44*m),(740*m,252*m)]))
        XCTAssertFalse(fits([(start,28*m),(744*m,280*m)])) // single run preferred
        XCTAssertFalse(fits([(start,28*m),(736*m,252*m)]))
        XCTAssertFalse(fits([(start,28*m),(741*m,UInt.max)]))
        XCTAssertFalse(Plan.pair(above: UInt.max-1, ceiling: .max, runs: good))
        for head in 0...60 {
            for tail in 235...284 {
                let a = UInt(head)*m, b = UInt(tail)*m
                let expected = head >= 28 && tail >= 252 && tail < 280 && head + tail < 316
                XCTAssertEqual(fits([(start,a),(limit-b,b)]), expected)
            }
        }
    }

    func testPreflightCountsTheProtectedPrefixOnlyOnce() {
        let base = """
        edition=1023-local-ix
        fit=room
        lease=until-pool
        heldMiB=708
        afterWindowMiB=708
        tailHoldMiB=0
        lowMiB=624
        highMiB=266
        stagedMiB=624
        upperHoldMiB=252
        upperPrefixMiB=28
        state=ready
        """
        let split = DeckLaunchProfile(base)
        XCTAssertTrue(split.tested && split.leased && split.split)
        XCTAssertEqual(split.codeMiB, 592)
        XCTAssertEqual(split.mainMiB, 280)
        XCTAssertTrue(split.detail.contains("28 + 252"))
        for line in ["stagedMiB=399", "stagedMiB=625", "highMiB=251", "upperHoldMiB=251",
                     "upperPrefixMiB=27", "afterWindowMiB=704", "heldMiB=704", "tailHoldMiB=4",
                     "state=starting", "fit=blocked", "lease=unknown"] {
            XCTAssertFalse(DeckLaunchProfile(base + "\n" + line).tested, line)
        }
        let patched = DeckLaunchProfile(base + "\nheldMiB=704\ntailHoldMiB=4\nupperHoldMiB=280\nupperPrefixMiB=0\nhighMiB=300")
        XCTAssertTrue(patched.tested && patched.leased && !patched.split)
        let failed = DeckLaunchProfile(base + "\nfit=blocked\nstackOverlap=true")
        XCTAssertEqual(failed.image, .busy)
        XCTAssertTrue(failed.stackOverlap && !failed.tested)
    }
}
