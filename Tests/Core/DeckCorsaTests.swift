// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation
import XCTest
@testable import DeckCore

final class DeckCorsaTests: XCTestCase {
    private var base: URL!
    private var files: DeckCorsa.Files!
    private let fm = FileManager.default
    private let user = "users/mobile/Documents/Assetto Corsa/cfg/"
    private let screen = DeckDisplayPolicy.Mode(w: 1560, h: 720)

    private func put(_ file: String, _ text: String = "x") throws {
        let url = base.appendingPathComponent(file)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
    }

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base.appendingPathComponent("users"), withIntermediateDirectories: true)
        for path in ["AssettoCorsa.exe", "acs.exe", "content/cars/test/data.acd", "content/cars/test/test.kn5",
                     "content/cars/test/skins/red/preview.jpg", "content/tracks/test/circuit.kn5",
                     "content/tracks/test/short/data/surfaces.ini", "content/weather/clear/weather.ini",
                     "system/locales/chs.ini"] { try put("game/" + path) }
        try put("game/content/cars/test/ui/ui_car.json", #"{"name":"Test Car"}"#)
        try put("game/content/tracks/test/models_short.ini", "[MODEL_0]\r\nFILE=Circuit.kn5\r\n")
        try put("game/cfg/controls.ini", "[HEADER]\nINPUT_METHOD=KEYBOARD\n")
        try put("game/cfg/video.ini", "[VIDEO]\nWIDTH=800\nHEIGHT=600\n")
        try put("game/cfg/launcher.ini", "[WINDOW]\n")
        try put("game/cfg/race.ini", "[RACE]\nCARS=4\n[REMOTE]\nACTIVE=1\n")
        files = DeckCorsa.Files(game: try DeckFileRoot(base: base, relative: DeckFilePath("game"), windows: #"C:\game"#),
                                drive: base)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    func testOnlyDefaultSteamLauncher() {
        func eligible(_ exe: String?, id: Int = 244210, args: String = "", custom: Bool = false) -> Bool {
            DeckCorsa.eligible(appID: id, arguments: args, executable: exe, custom: custom)
        }
        XCTAssertTrue(eligible(nil))
        XCTAssertTrue(eligible(#".\ASSETTOCORSA.EXE"#))
        XCTAssertFalse(eligible(nil, id: 1))
        XCTAssertFalse(eligible("acs.exe"))
        XCTAssertFalse(eligible("mod/AssettoCorsa.exe"))
        XCTAssertFalse(eligible("AssettoCorsa.exe", args: "-server"))
        XCTAssertFalse(eligible("AssettoCorsa.exe", custom: true))
    }

    func testInstalledContentAndLayout() throws {
        try put("game/content/cars/preview/ui/ui_car.json", "{}")
        try put("game/content/cars/preview/skins/test/preview.jpg")
        try put("game/content/cars/preview/collider.kn5")
        try put("game/content/cars/preview/data.acd")
        try put("game/content/tracks/test/models_long.ini", "FILE=missing.kn5")
        try put("game/content/tracks/test/long/data/surfaces.ini")
        try put("game/content/tracks/uninstalled/ui/ui_track.json", "{}")
        try put("game/content/weather/fog/preview.jpg")
        let catalog = try files.catalog()
        XCTAssertEqual(catalog.cars.map(\.name), ["Test Car"])
        XCTAssertEqual(catalog.tracks.map(\.id), ["test/short"])
        XCTAssertEqual(catalog.weather, ["clear"])
        let choice = try catalog.resolve(.init())
        XCTAssertEqual(choice.skin, "red")
        XCTAssertEqual(choice.track, "test/short")
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent("users/mobile").path))
        try fm.removeItem(at: base.appendingPathComponent("game/content/tracks/test/circuit.kn5"))
        XCTAssertThrowsError(try files.prepare(choice, display: screen))
    }

    func testFirstRunAndReversibleSetup() throws {
        let choice = try files.catalog().resolve(nil)
        XCTAssertNil(try files.latest())
        let plan = try XCTUnwrap(files.prepare(choice, display: screen))
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent(user + "race.ini").path))
        try plan.commit(overwrite: true)
        plan.discard()
        let race = try read(user + "race.ini")
        for key in ["MODEL=test", "SKIN=red", "TRACK=test", "CONFIG_TRACK=short", "CARS=1",
                    "NAME=clear", "SPAWN_SET=PIT", "TYPE=1", "ACTIVE=0"] { XCTAssertTrue(race.contains(key), key) }
        let video = try read(user + "video.ini")
        for key in ["AASAMPLES=2", "SHADOW_MAP_SIZE=1024", "WIDTH=1560", "HEIGHT=720"] {
            XCTAssertTrue(video.contains(key))
        }
        XCTAssertEqual(try read(user + "controls.ini"), try read("game/cfg/controls.ini"))
        XCTAssertEqual(try read(user + "launcher.ini"), try read("game/cfg/launcher.ini"))
        XCTAssertNil(try files.prepare(choice, display: screen))
        try XCTUnwrap(files.latest()).undo()
        XCTAssertNil(try files.latest())
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent(user + "race.ini").path))
        XCTAssertEqual(try read("game/cfg/race.ini"), "[RACE]\nCARS=4\n[REMOTE]\nACTIVE=1\n")
    }

    @MainActor
    func testGameLanguageSurvivesInterfaceSwitchReopenAndUndo() throws {
        // Change the test process's interface without persisting a preference.
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let saved = defaults.volatileDomain(forName: domain)
        func apply(_ values: [String: Any]) {
            defaults.removeVolatileDomain(forName: domain)
            defaults.setVolatileDomain(values, forName: domain)
            DeckLanguage.refresh()
        }
        defer { apply(saved) }
        func select(_ language: DeckLanguage) {
            var values = saved
            values[DeckLanguage.Preference.key] = language.rawValue
            apply(values)
            XCTAssertEqual(DeckLanguage.current, language)
        }

        let path = user + "launcher.ini"
        let launcher = base.appendingPathComponent(path)
        let template = "[WINDOW]\r\nLANGUAGE=it\r\n"
        let selected = "\u{feff}[WINDOW]\r\nLANGUAGE=fr\r\nCUSTOM=keep\r\n"
        try put("game/cfg/launcher.ini", template)
        let choice = try files.catalog().resolve(nil)
        for existing in [false, true] {
            if existing { try put(path, selected) }
            select(.chinese)
            let plan = try XCTUnwrap(files.prepare(choice, display: screen))
            try plan.commit(overwrite: true)
            XCTAssertEqual(try Data(contentsOf: launcher), Data((existing ? selected : template).utf8))

            select(.english)
            let reopened = DeckCorsa.Files(game: files.game, drive: base)
            XCTAssertNil(try reopened.prepare(choice, display: screen))
            XCTAssertEqual(try Data(contentsOf: launcher), Data((existing ? selected : template).utf8))
            try XCTUnwrap(reopened.latest()).undo()
            if existing { XCTAssertEqual(try Data(contentsOf: launcher), Data(selected.utf8)) }
            else { XCTAssertFalse(fm.fileExists(atPath: launcher.path)) }
            XCTAssertEqual(try read("game/cfg/launcher.ini"), template)
        }
    }

    func testFirstRunRejectsConfigImportedWhileStaging() throws {
        try put("incoming/controls.ini", "imported controls")
        try put("incoming/video.ini", "imported graphics")
        var choice = try files.catalog().resolve(nil)
        choice.graphics = .existing
        let incoming = base.appendingPathComponent("incoming")
        let cfg = base.appendingPathComponent(user)
        // Import after the snapshot and vault creation, before the first file.
        XCTAssertThrowsError(try files.prepare(choice, display: screen) { root, title in
            let batch = try DeckFileBatch(root, title: title)
            try self.fm.moveItem(at: incoming, to: cfg)
            return batch
        }) { XCTAssertEqual($0 as? DeckFileError, .changed) }
        XCTAssertNil(try files.latest())
        XCTAssertFalse(fm.fileExists(atPath: cfg.appendingPathComponent("race.ini").path))
        XCTAssertEqual(try read(user + "controls.ini"), "imported controls")
        XCTAssertEqual(try read(user + "video.ini"), "imported graphics")

        let retry = try XCTUnwrap(files.prepare(choice, display: screen))
        try retry.commit(overwrite: true)
        XCTAssertEqual(try read(user + "controls.ini"), "imported controls")
        XCTAssertEqual(try read(user + "video.ini"), "imported graphics")
        try XCTUnwrap(files.latest()).undo()
        XCTAssertEqual(try read(user + "controls.ini"), "imported controls")
        XCTAssertEqual(try read(user + "video.ini"), "imported graphics")
    }

    func testFirstRunRejectsConfigImportedBeforeCommit() throws {
        var choice = try files.catalog().resolve(nil)
        choice.graphics = .existing
        let plan = try XCTUnwrap(files.prepare(choice, display: screen))
        defer { plan.discard() }
        try put(user + "controls.ini", "new controls")
        try put(user + "video.ini", "new graphics")
        XCTAssertThrowsError(try plan.commit(overwrite: true)) { XCTAssertEqual($0 as? DeckFileError, .changed) }
        XCTAssertEqual(try read(user + "controls.ini"), "new controls")
        XCTAssertEqual(try read(user + "video.ini"), "new graphics")
        XCTAssertNil(try files.latest())
    }

    func testPreservesExistingControlsAndVideo() throws {
        try put(user + "controls.ini", "custom controls")
        try put(user + "race.ini", "saved race")
        try put(user + "video.ini", "custom graphics")
        var choice = try files.catalog().resolve(nil)
        choice.graphics = .existing
        let plan = try XCTUnwrap(files.prepare(choice, display: screen))
        try plan.commit(overwrite: true)
        XCTAssertEqual(try read(user + "controls.ini"), "custom controls")
        XCTAssertEqual(try read(user + "video.ini"), "custom graphics")
        try XCTUnwrap(files.latest()).undo()
        XCTAssertEqual(try read(user + "race.ini"), "saved race")
    }

    func testStaleProfileAndNoSymlinks() throws {
        let choice = try files.catalog().resolve(nil)
        try put(user + "race.ini", "initial")
        let plan = try XCTUnwrap(files.prepare(choice, display: screen))
        defer { plan.discard() }
        try put(user + "race.ini", "changed since staging")
        XCTAssertThrowsError(try plan.commit(overwrite: true))
        XCTAssertEqual(try read(user + "race.ini"), "changed since staging")
        let link = base.appendingPathComponent(user + "video.ini")
        try fm.createSymbolicLink(at: link, withDestinationURL: base.appendingPathComponent("game/cfg/video.ini"))
        XCTAssertThrowsError(try files.prepare(choice, display: screen))
    }

    func testINIAndSettings() throws {
        let existing = Data("\u{feff}[video]\r\nAASAMPLES=4\r\nUNRELATED=keep\r\n".utf8)
        let output = try DeckCorsa.video(existing, graphics: .performance, width: screen.w, height: screen.h)
        let text = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("\u{feff}[video]\r\nAASAMPLES=1\r\nUNRELATED=keep\r\n"))
        XCTAssertTrue(text.contains("SHADOW_MAP_SIZE=512\r\n"))
        XCTAssertThrowsError(try DeckCorsa.edit(Data("[x]\nK=1\nk=2".utf8), ["X":["K":"0"]]))
        XCTAssertThrowsError(try DeckCorsa.edit(Data("[x]\n[X]\n".utf8), ["X":["K":"0"]]))
        XCTAssertThrowsError(try DeckCorsa.video(existing, graphics: .balanced, width: 0, height: 0))
        for bad in ["..", " ../foo", "C:\\tmp", "a\nB=4", "a;comment", "x[foo]"] {
            XCTAssertFalse(DeckCorsa.identifier(bad))
        }
    }
}
