// SPDX-License-Identifier: GPL-3.0-only
import Foundation

enum SteamLog {
    static func event(_ line: String) {}
    static func trace(_ line: String) {}
}
enum MadeiraConfig {
    static func get(_ key: String) -> String? { nil }
    static func set(_ key: String, _ value: String?) {}
}

// Only linked into this host test. Includes a negative type check so a
// class with a matching name and no port implementation cannot opt in.
@objc(IDeckSteamPort_42) final class TestPort: NSObject, DeckMacPort {
    static let builds = [SteamMacCheck.build]
}
@objc(IDeckSteamPort_43) final class Unrelated: NSObject {}

@main enum SteamMacCheck {
    static let build = DeckMacGame.Build(appID: 42, buildID: 123, depotID: 44, manifestID: 998, bundle: "Test.app")

    static func product(id: UInt32 = 42) -> SteamAppInfo {
        let text = #"""
        "appinfo"
        {
            "common" { "name" "Test" "type" "game" "oslist" "windows,macos" "osextended" "macos64,macosapplesilicon" }
            "config" { "installdir" "Test" "launch" {
                "0" { "executable" "game.exe" "config" { "oslist" "windows" } }
                "1" { "executable" "Test.app" "config" { "oslist" "macos" } }
            } }
            "depots" {
                "43" { "config" { "oslist" "windows" } "manifests" { "public" { "gid" "997" "download" "70" } } }
                "44" { "config" { "oslist" "macos" } "manifests" { "public" { "gid" "998" "download" "42" } } }
                "45" { "manifests" { "public" { "gid" "999" "download" "3" } } }
                "branches" { "public" { "buildid" "123" } }
            }
        }
        """#
        return SteamAppInfo.parse(appID: id, from: Data(text.utf8))!
    }

    @MainActor static func checkCatalogLanguages() throws {
        let fixture = #"""
        "appinfo" {
            "common" {
                "name" "Original"
                "name_localized" { "schinese" "测试游戏" "english" "English Title" }
                "library_assets_full" {
                    "library_capsule" {
                        "image2x" { "schinese" "zh.jpg" "english" "../invalid" }
                        "image" { "english" "en.jpg" }
                    }
                    "library_hero" { "image" { "schinese" "hero-zh.jpg" "english" "hero-en.jpg" } }
                }
                "header_image" { "schinese" "header.jpg" "english" "header.jpg" }
            }
            "config" { "installdir" "Stable Folder" }
        }
        """#
        let product = SteamAppInfo.parse(appID: 456, from: Data(fixture.utf8))!
        var item = SteamOwnedGame(product)
        precondition(item.englishListing?.header == nil && item.libraryCapsule == "zh.jpg")
        let defaults = UserDefaults.standard
        let saved = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(saved, forName: UserDefaults.argumentDomain)
            DeckLanguage.refresh()
        }
        for language in DeckLanguage.allCases {
            var values = saved
            values[DeckLanguage.Preference.key] = language.rawValue
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
            DeckLanguage.refresh()
            let zh = language == .chinese
            precondition(item.catalogName == (zh ? "测试游戏" : "English Title"))
            precondition(item.catalogCapsule == (zh ? "zh.jpg" : "en.jpg"))
            precondition(item.catalogHero == (zh ? "hero-zh.jpg" : "hero-en.jpg"))
            precondition(item.catalogHeader == "header.jpg")
            precondition(item.name == "Original" && item.installDir == "Stable Folder")
            let copy = try JSONDecoder().decode(SteamOwnedGame.self, from: JSONEncoder().encode(item))
            precondition(copy.englishListing == item.englishListing)
        }
        item.englishListing = nil
        let legacy = try JSONDecoder().decode(SteamOwnedGame.self, from: JSONEncoder().encode(item))
        precondition(legacy.englishListing == nil && legacy.catalogCapsule == "zh.jpg")
        print("PASS bilingual Steam metadata, assets, identity and legacy cache")
    }

    @MainActor static func main() async throws {
        try checkCatalogLanguages()
        let files = URL(fileURLWithPath: CommandLine.arguments[1])
        try DeckMacInstall.validate(build, at: files)
        try testGameClient()
        try testMacSaves()
        try await testClientSession()
        try testTrial(in: files)
        try await testSourceRecovery()
        try await testProbe(in: files)
        var editions = product(id: 700_001)
        editions.depots.append(.init(depotID: 99, oslist: "macos", manifests: ["public": 122]))
        let channel = editions.deckMacChannel!
        precondition(channel.macBase == [44, 99])
        let entitled: [(UInt32, UInt64)] = [(44, 998), (45, 999)]
        precondition(channel.accepts(entitled, excluding: [99], pinned: false))
        precondition(!channel.accepts(entitled, excluding: [], pinned: false))
        precondition(!channel.accepts(entitled, excluding: [99], pinned: true))
        precondition(!channel.accepts([(45,999)], excluding: [44,99], pinned: false))
        precondition(!channel.accepts([(44,998)], excluding: [45,99], pinned: false))
        precondition(!channel.accepts([(44,997),(45,999)], excluding: [99], pinned: false))
        precondition(!channel.accepts(entitled + [(44,998)], excluding: [99], pinned: false))
        let fields: SteamValue = .object(["appid": .text("700001"), "buildid": .text("123"),
            "installdir": .text("Test"), "stateflags": .text("4"), "ideckplatform": .text("macos"),
            "installeddepots": .object(["44": .object(["manifest": .text("998")]),
                                        "45": .object(["manifest": .text("999")])])])
        let editionRecord = DeckMacTrial.Record(fields, appID: editions.appID, folder: "Test")!
        let authorized = try editionRecord.source(editions, licenses: [44,45])
        precondition(authorized.depots == [44:998,45:999])
        for licenses: Set<UInt32>? in [nil, [], [99], [44,45,99], [45]] {
            do {
                _ = try editionRecord.source(editions, licenses: licenses)
                preconditionFailure("unproven missing base")
            } catch DeckMacTrial.Failure.changed {}
        }

        precondition(!DeckMacBundle.isArmMacExecutable(files.appendingPathComponent("mobile")))
        precondition(!DeckMacBundle.isArmMacExecutable(files.appendingPathComponent("Test.app/Contents/Frameworks/library.dylib")))
        let app = product()
        precondition(DeckMacPorts.supported(app) == [build])
        precondition(DeckMacPorts.port(43) == nil && DeckMacPorts.port(44) == nil)
        precondition(app.deckArmMac && app.installableOnWindows && app.deckMacDepotIDs == [44])
        precondition(app.installDepots(os: "macos").map(\.depotID) == [44, 45])
        precondition(app.installDepots().map(\.depotID) == [43, 45])
        precondition(app.downloadSize(for: "macos") == 45 && app.downloadSize(for: "windows") == 73)
        precondition(app.deckMacBuild([build]) == build && app.deckMacBuild([]) == nil)
        var localized = app
        localized.depots += [
            .init(depotID: 46, oslist: "windows", manifests: ["public": 21], language: "schinese"),
            .init(depotID: 47, oslist: "macos", manifests: ["public": 22], language: "english"),
            .init(depotID: 48, oslist: "macos", osarch: "32", manifests: ["public": 23], language: "schinese")
        ]
        let macProduct = localized.deckMacProduct
        precondition(macProduct.depotLanguage == "english")
        precondition(macProduct.installDepots(os: "macos").map(\.depotID) == [44, 45, 47])
        precondition(localized.installDepots().map(\.depotID) == [43, 45, 46])
        for edit: (inout SteamAppInfo) -> Void in [
            { $0.deckOSExtended = "macos64" }, { $0.oslist = "windows" },
            { $0.buildID += 1 }, { $0.branch = "beta" },
            { $0.depots.append(.init(depotID: 49, oslist: "macos", fromApp: 55)) },
            { $0.launches[1].executable = "Other.app" }, { $0.launches[1].osarch = "32" },
            { $0.launches[1].requiredDLC = "52" }, { $0.launches[1].type = "server" },
            { info in info.depots[info.depots.firstIndex { $0.depotID == 44 }!].manifests["public"] = 999 },
            { info in info.depots[info.depots.firstIndex { $0.depotID == 44 }!].osarch = "32" },
            { info in info.depots[info.depots.firstIndex { $0.depotID == 44 }!].oslist = "" }
        ] {
            var copy = app
            edit(&copy)
            precondition(copy.deckMacBuild([build]) == nil)
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try await testFiles(root)
        try testDLC(app, in: root)
        try testLibrary(in: root)
        try testJIT(in: root)
        try await testPacks(in: root)
        try testSparse(in: root)
        let journal = root.appendingPathComponent("downloading/42")
        try fm.createDirectory(at: journal, withIntermediateDirectories: true)
        func choose(_ info: SteamAppInfo = product()) throws -> DeckMacChannel? {
            try DeckMacInstall.choose(info, steamApps: root)
        }
        func mustReject(_ info: SteamAppInfo = product()) throws {
            do { _ = try choose(info); preconditionFailure("unsafe platform choice") }
            catch SteamFileError.invalid { }
        }
        let fresh = try choose()!
        precondition(fresh.manifests == [44: 998, 45: 999] && fresh.bundles == ["Test.app"])
        let suite = UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        precondition(DeckMacOffer(app)?.download == 45 && DeckMacOffer(app)?.hasWindows == true)
        DeckMacInstall.preferWindows(true, for: app.appID, defaults: preferences)
        precondition(DeckMacInstall.preferred(app, steamApps: root, defaults: preferences) == .windows)
        let manual = try DeckMacInstall.choose(app, steamApps: root, defaults: preferences)
        precondition(manual == nil)
        DeckMacInstall.preferWindows(false, for: app.appID, defaults: preferences)
        precondition(DeckMacInstall.preferred(app, steamApps: root, defaults: preferences) == .macos)
        let automatic = try DeckMacInstall.choose(app, steamApps: root, defaults: preferences)
        precondition(automatic == fresh)
        let program = "Test.app/Contents/MacOS/Test"
        let plist = "Test.app/Contents/Info.plist"
        func listed(_ names: [String]) throws -> DeckMacFiles {
            var depot = DepotManifest(depotID: 44, manifestGID: 998, creationTime: 0,
                                      totalUncompressedSize: 0, totalCompressedSize: 0)
            depot.files = names.map { .init(filename: $0, size: 1, flags: 0, chunks: []) }
            return try DeckMacFiles([depot], in: files)
        }
        let declared = try listed([plist, program])
        try DeckMacInstall.validate(fresh, at: files, files: declared)
        let differentCase = DeckMacChannel(appID: fresh.appID, buildID: fresh.buildID, branch: fresh.branch,
                                            manifests: fresh.manifests, bundles: ["TEST.app"])
        try DeckMacInstall.validate(differentCase, at: files, files: declared)
        precondition(!declared.containsApplication("../Test.app", in: files))
        for missing in [[plist], [program], [plist, program + "2"]] {
            let stale = try listed(missing)
            do { try DeckMacInstall.validate(fresh, at: files, files: stale); preconditionFailure("stale program") }
            catch SteamFileError.invalid { }
        }
        do {
            let ambiguous = try listed([plist, program, "TEST.app/Contents/Info.plist"])
            precondition(!ambiguous.containsApplication("Test.app", in: files))
        } catch SteamFileError.invalid { /* case-insensitive volume */ }
        do { try DeckMacInstall.validate(fresh, at: root, files: declared); preconditionFailure("missing bundle") }
        catch SteamFileError.invalid { }
        var intel = app
        intel.deckOSExtended = "macos64"
        precondition(DeckMacPorts.supported(intel).isEmpty)
        let unported = try choose(intel)
        precondition(unported == nil && intel.deckMacBuild([build]) == nil)
        precondition(DeckMacInstall.preferred(intel, steamApps: root) == .windows)
        precondition(DeckMacOffer(intel)?.cpu == .unspecified)
        // A 64-bit launch option alone cannot tell Intel from Apple silicon.
        var ambiguous = intel
        ambiguous.launches[1].osarch = "64"
        precondition(DeckMacOffer(ambiguous)?.cpu == .unspecified)
        ambiguous.launches[1].osarch = "32"
        ambiguous.deckOSExtended = "macosapplesilicon"
        precondition(DeckMacOffer(ambiguous)?.cpu == .only32)
        precondition(ambiguous.deckTrialEntry == .application("Test.app"))
        var mixed = ambiguous
        mixed.launches[1].executable = "Old.app"
        mixed.launches.append(app.launches[1])
        precondition(mixed.deckTrialEntry == .application("Test.app"))
        precondition(DeckMacInstall.preferred(ambiguous, steamApps: root) == .windows)
        var markerCase = app
        markerCase.launches[1].executable = #"Test.app\contents\MacOS\Test"#
        precondition(markerCase.deckTrialEntry == .application("Test.app"))
        precondition(markerCase.deckMacBuild([build]) == build)
        markerCase.launches.append(app.launches[1])
        markerCase.launches[1].executable = #"Other.app\contents\MacOS\Test"#
        precondition(markerCase.deckTrialEntry == nil)

        var standalone = app
        standalone.launches[1].executable = "./test"
        precondition(standalone.deckTrialEntry == .standalone("test") && standalone.deckMacCPU == .appleSilicon)
        standalone.launches[1].executable = "./Test.app"
        precondition(standalone.deckTrialEntry == .application("Test.app"))
        precondition(standalone.deckMacBuild([build]) == build)
        standalone.launches[1].executable = "./../Test.app"
        precondition(standalone.deckTrialEntry == nil)
        let automaticDefault = DeckMacInstall.Selection(id: 42, build: 123, windows: true, cpu: .unspecified,
                                                         defaults: preferences)
        precondition(automaticDefault.platform == .macos && automaticDefault.recommended == .windows)
        DeckMacInstall.preferWindows(nil, for: 42, defaults: preferences)
        func preference(_ info: SteamAppInfo) -> DeckMacGame.Platform {
            DeckMacInstall.preferred(info, steamApps: root, defaults: preferences)
        }
        precondition(preference(intel) == .windows && preference(app) == .macos)
        for arch in [DeckMacBundle.Architecture.intel64, .intel32, .script] {
            DeckMacInstall.remember(arch, id: 42, build: 123, defaults: preferences)
            let manual = try DeckMacInstall.choose(app, steamApps: root, defaults: preferences)
            precondition(preference(app) == .windows && manual == nil)
            var newer = app
            newer.buildID += 1
            precondition(preference(newer) == .macos)
            DeckMacInstall.preferWindows(false, for: 42, defaults: preferences)
            precondition(preference(app) == .macos)
            DeckMacInstall.preferWindows(nil, for: 42, defaults: preferences)
        }
        DeckMacInstall.remember(.apple, id: 42, build: 123, defaults: preferences)
        precondition(preference(intel) == .macos)
        var changedCPU = intel
        changedCPU.buildID += 1
        precondition(preference(changedCPU) == .windows)
        // A manual setting from an older build remains a real user choice.
        preferences.set(true, forKey: "ideck.steam.windows.42")
        precondition(preference(app) == .windows)
        var macOnly = intel
        macOnly.oslist = "macos"
        macOnly.depots.removeAll { $0.depotID == 43 }
        let only = try choose(macOnly)
        precondition(!macOnly.installableOnWindows && only == fresh)
        var shared = macOnly
        shared.depots.removeAll { $0.depotID == 44 }
        shared.launches = []
        precondition(shared.deckMacChannel?.manifests == [45: 999])
        shared.oslist = "macos,windows"
        precondition(!shared.deckOffersMac)
        shared.launches = [intel.launches[1]]
        shared.launches[0].executable = "Launcher.sh"
        precondition(shared.deckMacChannel?.manifests == [45: 999])
        shared.launches[0].executable = "../Bad.app"
        precondition(shared.deckMacChannel == nil)
        var win = app
        win.oslist = "windows"
        win.depots.removeAll { $0.depotID == 44 }
        let windowsOnly = try choose(win)
        precondition(windowsOnly == nil)
        var missing = app
        missing.depots[missing.depots.firstIndex { $0.depotID == 44 }!].manifests = [:]
        try mustReject(missing)
        var beta = app
        beta.branch = "test"
        beta.depots[beta.depots.firstIndex { $0.depotID == 44 }!].manifests["test"] = 1234
        let test = try choose(beta)
        precondition(test?.branch == "test" && test?.manifests == [44: 1234, 45: 999])
        let paused = journal.appendingPathComponent("depot_43_997.journal")
        try Data().write(to: paused)
        precondition(DeckMacInstall.pending(42, steamApps: root) == .windows)
        let resume = try choose()
        precondition(resume == nil)
        try fm.removeItem(at: paused)
        try Data().write(to: journal.appendingPathComponent(DeckMacInstall.marker))
        precondition(DeckMacInstall.pending(42, steamApps: root) == .macos)
        let resumed = try choose(intel)
        precondition(resumed == fresh)
        try mustReject(win)
        try fm.removeItem(at: journal)
        precondition(DeckMacInstall.pending(42, steamApps: root) == nil)

        let orphan = root.appendingPathComponent("common/Test")
        let oldGame = orphan.appendingPathComponent("Test.app")
        try fm.createDirectory(at: oldGame, withIntermediateDirectories: true)
        try mustReject()
        try mustReject(intel)
        precondition(fm.fileExists(atPath: oldGame.path))
        try fm.removeItem(at: oldGame)
        try Data().write(to: orphan.appendingPathComponent("game.exe"))
        try mustReject()
        try fm.removeItem(at: orphan)

        func record(_ id: Int, mac: Bool, version: UInt64 = 998) throws -> SteamValue {
            try AppManifestWriter.writeManifest(appID: 42, name: "Test", installDir: "Test", buildID: 123,
                steamID: 0, steamAppsPath: root.path, installedDepots: [.init(depotID: id, manifestGID: version)],
                deckMac: mac)
            return SteamInstallFiles.record(appID: 42, steamApps: root)!
        }
        let windows = try record(43, mac: false)
        let update = try choose()
        precondition(update == nil && windows["iDeckPlatform"] == nil)
        precondition(!DeckMacPorts.matches(windows, appID: 42, folder: "Test"))
        precondition(DeckMacInstall.installedBuild(windows, folder: "Test", supported: [build]) == nil)
        let imported = try record(44, mac: false)
        precondition(DeckMacInstall.isMac(imported, macDepots: app.deckMacDepotIDs))
        precondition(DeckMacPorts.matches(imported, appID: 42, folder: "Test"))
        precondition(!DeckMacPorts.matches(imported, appID: 43, folder: "Test"))
        let existingMac = try choose(intel)
        precondition(existingMac == fresh)
        let mac = try record(44, mac: true)
        precondition(DeckMacInstall.isMac(mac, macDepots: []))
        precondition(DeckMacInstall.installedBuild(mac, folder: "Test", supported: [build]) == build)
        precondition(DeckMacInstall.installedBuild(mac, folder: "Other", supported: [build]) == nil)
        let newer = try record(44, mac: true, version: 999)
        precondition(!DeckMacPorts.matches(newer, appID: 42, folder: "Test"))
        precondition(DeckMacInstall.installedBuild(newer, folder: "Test", supported: [build]) == nil)
        // A bad record must not be treated as permission to replace an existing
        // installation, including after switching to a build without the port.
        let acf = root.appendingPathComponent("appmanifest_42.acf")
        let damaged = Data("partial record".utf8)
        try damaged.write(to: acf)
        try mustReject()
        try mustReject(intel)
        let retained = try Data(contentsOf: acf)
        precondition(retained == damaged)
        print("Steam Mac: PICS, depots, cache, resume, update and launch checks passed")
    }
}
