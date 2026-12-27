// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

// Keep every observation in memory, including writes later overwritten.
final class UserDefaults {
    static let standard = UserDefaults()
    private var values = [String: String]()
    var writes = [String]()
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) {
        values[key] = value
        writes.append("\(key)=\(value)")
    }
    func removeObject(forKey key: String) {
        values.removeValue(forKey: key)
        writes.append("\(key)=nil")
    }
}

enum SteamRuntimeFiles { static let relativeRoot = "main" }
enum ExternalDrives { static let steamLibraries = ["second/steamapps"] }
enum DeckMacPacks {
    static let field = "packs"
    static let build = DeckMacGame.Build(appID: 42, buildID: 888, depotID: 420, manifestID: 1, bundle: "A.app")
}
enum DeckMacPorts {
    static func matches(_ state: SteamValue, appID: Int, folder: String) -> Bool { appID == 42 }
}
enum DeckMacStorage {
    static var reads = [String]()
    static func allocated(_ record: SteamValue, apps: URL) -> Int64? {
        reads.append(apps.deletingLastPathComponent().lastPathComponent)
        return record["bytes"]?.string.flatMap(Int64.init)
    }
}

@main enum ScanTests {
    static var probes = [String]()

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        func install(_ id: Int, _ name: String, _ fields: String = "", library: String = "main",
                     flags: Int = 4, platform: String = "macos") throws {
            let apps = root.appendingPathComponent("\(library)/steamapps")
            let directory = apps.appendingPathComponent("common/\(name)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let manifest = """
            AppState { appid \(id) name \(name) installdir \(name) StateFlags \(flags)
                iDeckPlatform \(platform) buildid 888 \(fields) }
            """
            try Data(manifest.utf8).write(to: apps.appendingPathComponent("appmanifest_\(id).acf"))
            if name == "Primary" {
                try FileManager.default.copyItem(at: root.appendingPathComponent("arm"),
                                                 to: directory.appendingPathComponent("Game"))
            } else {
                try Data("#!/bin/sh\n".utf8).write(to: directory.appendingPathComponent("helper.sh"))
            }
        }
        try install(42, "Primary", "packs yes bytes 123 InstalledDepots { 420 {} } UserConfig { BetaKey public }")
        // Even the rejected duplicate must contribute to the shared-depot calculation.
        try install(42, "Duplicate", "packs yes bytes 456 SharedDepots { 700 70 800 80 }", library: "second")
        try install(70, "Shared", "InstalledDepots { 700 {} }")
        try install(80, "Base", "InstalledDepots { 800 {} 801 {} }", library: "second")
        try install(90, "Beta", "UserConfig { BetaKey preview }")
        try install(91, "Custom", "CheckGuid { file guid }")
        try install(92, "Mixed", flags: 6)
        try install(93, "Partial", flags: 2)
        try install(94, "Windows", platform: "windows")

        let primary = root.appendingPathComponent("main/steamapps/appmanifest_42.acf")
        let parsed = MadeiraDock.game(manifest: try Data(contentsOf: primary), library: "main/steamapps")
        precondition(parsed?.id == 42 && parsed?.installed == true && parsed?.deckMac == true)
        precondition(probes.isEmpty && UserDefaults.standard.writes.isEmpty && DeckMacStorage.reads.isEmpty)

        var passed = true
        for pass in 1...2 {
            probes.removeAll()
            DeckMacStorage.reads.removeAll()
            let games = MadeiraDock.games(drive: root)
            let writes = UserDefaults.standard.writes
            print("Refresh \(pass) — probes \(probes), storage \(DeckMacStorage.reads), writes \(writes)")
            guard games.map(\.id) == [80, 90, 91, 92, 93, 42, 94],
                  let main = games.first(where: { $0.id == 42 }),
                  main.library == "main/steamapps", main.deckMacArchitecture == .apple,
                  main.deckMacBuildID == 888, main.deckMacReady, main.deckMacOnDemand,
                  main.deckMacDiskBytes == 123, main.deckDepotIDs == [420],
                  games.filter({ [80, 90, 91, 92].contains($0.id) }).allSatisfy({ $0.deckMacArchitecture == .script }),
                  DeckMacInstall.observed(42, build: 888) == .apple, DeckMacInstall.observed(42, build: 889) == nil,
                  DeckMacInstall.observed(80, build: 888) == .script, DeckMacInstall.observed(70, build: 888) == nil,
                  writes.count == 2, DeckMacStorage.reads == ["main"],
                  probes.sorted() == ["Base", "Beta", "Custom", "Mixed", "Primary"]
            else {
                print("Unexpected selected games or observations on refresh \(pass)")
                passed = false
                continue
            }
        }
        guard passed else { exit(1) }

        // The external copy becomes authoritative when the primary record disappears.
        try FileManager.default.removeItem(at: primary)
        DeckMacStorage.reads.removeAll()
        let external = MadeiraDock.games(drive: root).first { $0.id == 42 }
        guard external?.library == "second/steamapps", external?.deckMacArchitecture == .script,
              external?.deckMacDiskBytes == 456, DeckMacStorage.reads == ["second"],
              DeckMacInstall.observed(42, build: 888) == .script, UserDefaults.standard.writes.count == 3
        else {
            print("External installation did not replace the missing primary record")
            exit(1)
        }
        print("Mac install scan passed")
    }
}
