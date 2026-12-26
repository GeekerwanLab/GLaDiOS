// SPDX-License-Identifier: GPL-3.0-only
// The catalog, ZIP reader and installer are the real engine sources.
import Foundation
import CryptoKit

struct BCDGame {}

@main enum AspectChecks {
    typealias Installer = BCDAspectRatioInstaller
    static func test(_ result: @autoclosure () throws -> Bool,
                     _ label: StaticString = #function, line: UInt = #line) throws {
        let ok = try result()
        precondition(ok, "Failed \(label) at \(line)")
    }

    // Exercise all addressable INI rules without downloading any third-party software.
    // These fixtures check the adapter, not game compatibility.
    static func checkCatalog(_ catalog: BCDAspectRatioCatalog, _ tmp: URL) throws {
        let ids = Set((catalog.mods + catalog.authorDownloads).compactMap(\.numericAppID))
        let entries = ids.compactMap { catalog.mod(forSteamAppID: $0) }.filter(\.supportsResolutionSync)
        let folder = tmp.appendingPathComponent("catalog")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let installer = Installer(root: folder, vault: tmp.appendingPathComponent("catalog-records"))
        let source = tmp.appendingPathComponent("fixture.ini")
        var count = 0, automatic = 0
        for mod in entries {
            for rule in mod.effectiveIniRules {
                let start = "\u{feff}[\(rule.section)]\r\n\(rule.widthKey) = "
                func sample(_ w: Int, _ h: Int, _ x: Int, _ y: Int, initial: Bool = false) -> Data {
                    let body: String
                    switch rule.kind {
                    case .pixels: body = "\(w)\r\n\(rule.heightKey) = \(h)"
                    case .ratio: body = "\(x).00\r\n\(rule.heightKey) = \(y).0"
                    case .pixelsStringAuto where initial: body = "'auto'"
                    case .pixelsString, .pixelsStringAuto: body = "'\(w)x\(h)'"
                    }
                    return Data((start + body + "  ; note\r\n").utf8)
                }
                let initial = sample(1920, 1080, 16, 9, initial: true)
                let mini = try BCDAspectRatioINI.rewrite(initial, width: 1158, height: 756, rules: [rule])
                try test(mini.matched && mini.changed > 0 && mini.data == sample(1158, 756, 193, 126))
                let same = try BCDAspectRatioINI.rewrite(mini.data, width: 1158, height: 756, rules: [rule])
                try test(same.matched && same.changed == 0 && same.data == mini.data)
                let pro = try BCDAspectRatioINI.rewrite(same.data, width: 1210, height: 834, rules: [rule])
                try test(pro.matched && pro.changed > 0 && pro.data == sample(1210, 834, 605, 417))
                let duplicate = initial + Data("\(rule.widthKey) = 1\n".utf8)
                let bad = try BCDAspectRatioINI.rewrite(duplicate, width: 1158, height: 756, rules: [rule])
                try test(!bad.matched && bad.changed == 0 && bad.data == duplicate)
                count += 1

                // Stage only a synthetic config. The handoff back to the real
                // catalog entry exercises its path, enrollment and opt-out rules.
                guard mod.effectiveIniRules.count == 1, !mod.isManual, !mod.isAuthorDownload,
                      !mod.isOfflineOnly, !mod.isGraphicsProxy, mod.launcherReplacement == nil,
                      mod.effectiveBackups.isEmpty, let name = mod.iniFile, mod.files.contains(name) else { continue }
                try initial.write(to: source)
                var entry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mod)) as! [String: Any]
                entry["files"] = [name]
                entry["source"] = ["kind": "directory", "path": "example", "file_hashes": [name: try Installer.sha256Hex(of: source)]]
                let fixture = try JSONDecoder().decode(BCDAspectRatioModEntry.self, from: JSONSerialization.data(withJSONObject: entry))
                try installer.installFromDirectoryFiles(mod: fixture, downloadedFiles: [name: source],
                                                       resolution: (1158, 756), addedDllOverrides: [])
                let file = folder.appendingPathComponent(name)
                try test(try Data(contentsOf: file) == mini.data && installer.checkedStatus(mod).follows)
                try test(installer.followMonitor(mod, width: 1210, height: 834))
                try test(try Data(contentsOf: file) == pro.data)
                try test(!installer.followMonitor(mod, width: 1210, height: 834))
                let manual = pro.data + Data("; manual\r\n".utf8)
                try manual.write(to: file)
                try test(!installer.checkedStatus(mod).follows)
                try test(!installer.followMonitor(mod, width: 1158, height: 756))
                try test(try Data(contentsOf: file) == manual)
                try test(installer.remove(mod: mod).isEmpty && !installer.hasAnyInstalledMod())
                automatic += 1
            }
        }
        try test(automatic > 0 && count >= entries.count)
        print("PASS \(count) synthetic INI rules for \(entries.count) of \(ids.count) Steam IDs, \(automatic) automatic")
    }

    static func checkMirrors(_ installer: Installer, _ catalog: BCDAspectRatioCatalog, _ source: URL) throws {
        let template = catalog.mod(id: "dragon-ball-z-kakarot")!
        let name = template.iniFile!, directory = template.mirrorDestinations!.first!
        let bytes = Data("[Resolution]\nWidth=800\nHeight=600\n".utf8)
        try bytes.write(to: source)
        var entry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(template)) as! [String: Any]
        entry["files"] = [name]
        entry["source"] = ["kind": "directory", "path": "example", "destination": template.source.destination!,
                           "file_hashes": [name: try Installer.sha256Hex(of: source)]]
        let mod = try JSONDecoder().decode(BCDAspectRatioModEntry.self, from: JSONSerialization.data(withJSONObject: entry))
        try FileManager.default.createDirectory(at: installer.root.appendingPathComponent(directory),
                                                withIntermediateDirectories: true)
        let rec = try installer.installFromDirectoryFiles(mod: mod, downloadedFiles: [name: source],
                                      resolution: (1158, 756), addedDllOverrides: [])
        try test(rec.iniFiles.count == 2 && rec.iDeckManagedHash == nil)
        let first = installer.root.appendingPathComponent(rec.iniFiles[0])
        let second = installer.root.appendingPathComponent(rec.iniFiles[1])
        let valid = try Data(contentsOf: first)
        let broken = Data("[Resolution]\nWidth=800\n".utf8)
        try broken.write(to: second)
        try test((try? installer.syncResolution(mod: mod, width: 1210, height: 834)) == nil)
        try test(try Data(contentsOf: first) == valid && Data(contentsOf: second) == broken)
        try test(installer.record(for: mod.id) == rec)
        try valid.write(to: second)
        try installer.syncResolution(mod: mod, width: 1210, height: 834)
        let expected = Data("[Resolution]\nWidth=1210\nHeight=834\n".utf8)
        try test(try Data(contentsOf: first) == expected && Data(contentsOf: second) == expected)
        try test(!installer.followMonitor(mod, width: 1158, height: 756))
        try test(installer.remove(mod: mod).isEmpty && !installer.hasAnyInstalledMod())
    }

    static func main() throws {
        let catalogURL = URL(fileURLWithPath: CommandLine.arguments[1])
        try test(Installer.sha256Hex(of: catalogURL) == BCDAspectRatioCatalog.pinnedCatalogSHA256)
        let catalog = try BCDAspectRatioCatalog.parse(Data(contentsOf: catalogURL))
        let w = catalog.mod(forSteamAppID: 2358720)!
        try test(w.id == "wukongtweak" && !w.supportsResolutionSync && w.requiredNativeFirstDLLs == ["dsound"])
        try test((try? Installer.screenSettings(Data(), mod: w)) == nil)
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        let docs = tmp.appendingPathComponent("first/Documents")
        let game = docs.appendingPathComponent("steamapps/common/Example")
        let support = tmp.appendingPathComponent("receipts")
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        try checkCatalog(catalog, tmp)
        let stable = Installer.manifestFolder(root: game, documents: docs, support: support)
        let next = tmp.appendingPathComponent("after-update/Documents")
        let game2 = next.appendingPathComponent("steamapps/common/Example")
        try test(stable == Installer.manifestFolder(root: game2, documents: next, support: support))
        try test(stable != Installer.manifestFolder(root: game2, documents: docs, support: support))
        try test(stable != Installer.manifestFolder(root: game.appendingPathComponent("child"), documents: docs, support: support))
        let legacy = Installer.manifestFolder(root: game, documents: next, support: support)
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: legacy.appendingPathComponent("note"))
        try test(Installer.manifestFolder(root: game, documents: docs, support: support) == stable)
        try test(try Data(contentsOf: stable.appendingPathComponent("note")) == Data("legacy".utf8))

        let source = tmp.appendingPathComponent("user.zip"), staged = tmp.appendingPathComponent("stage.zip")
        let bytes = Data("; preserve this\r\n[Display]\r\nWidth = 800\r\nHeight = 600\r\n".utf8)
        try bytes.write(to: source)
        try Installer.stageArchive(source, at: staged)
        try test(try Data(contentsOf: staged) == bytes)
        let installer = Installer(root: game, vault: stable)
        try test((try? installer.installFromArchive(mod: w, archiveURL: staged, resolution: nil, addedDllOverrides: [])) == nil)
        try test(!installer.hasAnyInstalledMod() && (try fm.contentsOfDirectory(atPath: game.path)).isEmpty)
        let link = tmp.appendingPathComponent("linked.zip")
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        try test((try? Installer.stageArchive(link, at: tmp.appendingPathComponent("bad.zip"))) == nil)

        // Reuse an actual compatible catalog rule but use a synthetic local file.
        let template = catalog.mod(id: "astlibra-revision")!
        let name = template.iniFile!
        var entry = try JSONSerialization.jsonObject(with: JSONEncoder().encode(template)) as! [String: Any]
        entry["source"] = ["kind": "directory", "path": "example", "file_hashes": [name: try Installer.sha256Hex(of: source)]]
        entry["files"] = [name]
        func mod() throws -> BCDAspectRatioModEntry {
            try JSONDecoder().decode(BCDAspectRatioModEntry.self, from: JSONSerialization.data(withJSONObject: entry))
        }
        let m = try mod()
        let rec = try installer.installFromDirectoryFiles(mod: m, downloadedFiles: [name: source],
                                    resolution: (1158, 756), addedDllOverrides: [])
        try test(rec.appliedResolution == "1158x756" && rec.iDeckManagedHash?.count == 64)
        let ini = game.appendingPathComponent(name)
        let manifest = stable.appendingPathComponent(m.id + ".json")
        let baseline = try Data(contentsOf: manifest)
        try test(!installer.followMonitor(m, width: 1158, height: 756))
        try test(!installer.followMonitor(m, width: 0, height: 834))
        try test(!installer.followMonitor(m, width: 4097, height: 834))
        try test(try Data(contentsOf: manifest) == baseline)
        try test(installer.followMonitor(m, width: 1210, height: 834))
        let expected = Data("; preserve this\r\n[Display]\r\nWidth = 1210\r\nHeight = 834\r\n".utf8)
        try test(try Data(contentsOf: ini) == expected)
        try test(installer.record(for: m.id)?.appliedResolution == "1210x834")
        let original = try Data(contentsOf: manifest)
        try test(installer.checkedStatus(m).follows)
        for fragment in ["Height=834", "Width=1210\nWidth=5\nHeight=834", "Width=0\nHeight=0",
                         "Width=-1\nHeight=834", "Width=1210\nHeight=auto"] {
            let broken = Data(("[Display]\n" + fragment + "\n").utf8)
            try broken.write(to: ini)
            let state = installer.checkedStatus(m)
            try test(!state.follows && state.presence == .installed(appliedResolution: nil))
            try test((try? installer.syncResolution(mod: m, width: 1280, height: 720)) == nil)
            try test(!installer.followMonitor(m, width: 1158, height: 756))
            try test(try Data(contentsOf: ini) == broken && Data(contentsOf: manifest) == original)
        }
        try expected.write(to: ini)
        var unmanaged = try JSONDecoder().decode(BCDAspectRatioInstallRecord.self, from: original)
        unmanaged.iDeckManagedHash = nil
        try JSONEncoder().encode(unmanaged).write(to: manifest, options: .atomic)
        try test(!installer.followMonitor(m, width: 1920, height: 1080))
        try original.write(to: manifest, options: .atomic)
        entry["offline_only"] = true
        try test(!installer.followMonitor(mod(), width: 1920, height: 1080))
        entry["offline_only"] = false
        entry["wine_dll_overrides"] = ["dxgi=n,b"]
        try test(!installer.followMonitor(mod(), width: 1920, height: 1080))
        let manual = expected + Data("; manual settings\r\n".utf8)
        try manual.write(to: ini, options: .atomic)
        try test(!installer.checkedStatus(m).follows)
        try test(!installer.followMonitor(m, width: 1280, height: 720))
        try test(try Data(contentsOf: ini) == manual)
        try test(try Data(contentsOf: manifest) == original)
        let synced = try installer.syncResolution(mod: m, width: 1280, height: 720)
        try test(synced.iDeckManagedHash != nil && synced.appliedResolution == "1280x720")
        try test(installer.followMonitor(m, width: 1158, height: 756))
        try test(try String(contentsOf: ini, encoding: .utf8).contains("; manual settings"))
        try test(installer.remove(mod: m).isEmpty && !installer.hasAnyInstalledMod())
        try test(!fm.fileExists(atPath: ini.path))
        // A malformed file can still be installed unmodified. It must never
        // claim a resolution or opt into automatic sync until explicitly fixed.
        let partial = Data("[Display]\nWidth=1158\n".utf8)
        try partial.write(to: source)
        entry["wine_dll_overrides"] = [String]()
        entry["source"] = ["kind": "directory", "path": "example", "file_hashes": [name: try Installer.sha256Hex(of: source)]]
        let incomplete = try mod()
        let result = try installer.installFromDirectoryFiles(mod: incomplete, downloadedFiles: [name: source],
                                    resolution: (1158, 756), addedDllOverrides: [])
        try test(result.appliedResolution == nil && result.iDeckManagedHash == nil)
        try test(!installer.followMonitor(incomplete, width: 1210, height: 834))
        try test(try Data(contentsOf: ini) == partial)
        try (partial + Data("Height=756\n".utf8)).write(to: ini)
        let fixed = try installer.syncResolution(mod: incomplete, width: 1158, height: 756)
        try test(fixed.iDeckManagedHash != nil && installer.checkedStatus(incomplete).follows)
        try test(installer.remove(mod: incomplete).isEmpty && !installer.hasAnyInstalledMod())
        try checkMirrors(installer, catalog, source)
        print("PASS aspect ratio: local ZIP, receipts, migration, monitor sync, manual settings, removal")
    }
}
