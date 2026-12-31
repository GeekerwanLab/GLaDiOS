// SPDX-License-Identifier: GPL-3.0-only
import Foundation

// The fixture contains local plaintext file lists. No network, game or
// account material is required to run the real parser and file preparation.
struct ContentHostHealth: Sendable {}
enum ContentDecryptor {
    static func decryptChunk(encryptedData: Data, depotKey: Data) throws -> Data {
        fatalError("unexpected encrypted fixture")
    }
}

extension SteamMacCheck {
    static func prepare(_ manifests: [DepotManifest], root: URL, journal: URL,
                        mac: Bool = true, onDemand: Bool = false) throws -> DepotDownloader.Prepared {
        let plans = manifests.map {
            DepotDownloader.DepotPlan(depotID: $0.depotID, manifestGID: $0.manifestGID, key: Data(),
                manifest: $0, hosts: [], auth: [:], declaredSize: $0.totalUncompressedSize, health: .init())
        }
        return try DepotDownloader.prepare(plans: plans, installURL: root, journalDir: journal,
                                           mac: mac, onDemand: onDemand)
    }

    private static func expectCancellation(_ operation: @escaping @Sendable () throws -> Void) async throws {
        // Cancel the operation before it starts, without cancelling the test runner.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try operation()
        }
        do {
            try await task.value
            preconditionFailure("cancelled file operation succeeded")
        } catch is CancellationError { }
    }

    static func testFiles(_ root: URL) async throws {
        let fm = FileManager.default
        let directory = root.appendingPathComponent("files")
        let journal = root.appendingPathComponent("journal")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: journal, withIntermediateDirectories: true)
        let marker = journal.appendingPathComponent(DeckMacInstall.marker)
        try Data().write(to: marker)
        func parse(_ paths: [(String, String?)]) throws -> DepotManifest {
            var payload = ProtobufEncoder()
            for (name, link) in paths {
                var file = ProtobufEncoder()
                file.writeString(fieldNumber: 1, value: name)
                if let link {
                    file.writeUInt32(fieldNumber: 3, value: 0x200)
                    file.writeString(fieldNumber: 7, value: link)
                } else {
                    file.writeUInt64(fieldNumber: 2, value: 12)
                }
                payload.writeBytes(fieldNumber: 1, value: file.data)
            }
            return try DepotManifest.parse(depotID: 12, manifestGID: 33, data: payload.data)
        }
        let manifest = try parse([
            ("Kit\\Resources", "Versions/Current/Resources"),
            ("Kit/Kit", "Versions/Current/Kit"),
            ("Kit/Versions/Current", "A"),
            ("Kit/Versions/A/Kit", nil),
            ("Kit/Versions/A/Resources/Info.plist", nil),
            ("Kit/Versions/A/Resources/Main", "../Kit")
        ])
        let empty = try DeckMacFiles([], in: directory)
        try await expectCancellation { _ = try DeckMacFiles([], in: directory) }
        try await expectCancellation { try empty.finish(in: directory) }
        try await expectCancellation { try empty.verifyLinks(in: directory) }
        for pass in 0..<2 {
            let result = try prepare([manifest], root: directory, journal: journal)
            precondition(result.fileCount == 2 && result.totalUncompressed == 24)
            let files = result.macFiles!
            try await expectCancellation { try files.finish(in: directory) }
            try await expectCancellation { try files.verifyLinks(in: directory) }
            if pass == 0 {
                do {
                    try files.verifyLinks(in: directory)
                    preconditionFailure("missing links passed verification")
                } catch SteamFileError.invalid { }
                for entry in manifest.files where entry.linkTarget != nil {
                    var status = stat()
                    let path = directory.appendingPathComponent(entry.filename).path
                    precondition(lstat(path, &status) == -1 && errno == ENOENT)
                }
            } else {
                try files.verifyLinks(in: directory)
            }
            try files.finish(in: directory)
            try files.verifyLinks(in: directory)
            precondition(fm.fileExists(atPath: marker.path))
            let link = directory.appendingPathComponent("Kit/Resources/Main")
            let target = directory.appendingPathComponent("Kit/Versions/A/Kit")
            precondition(link.resolvingSymlinksInPath() == target.resolvingSymlinksInPath())
        }
        let other = root.appendingPathComponent("windows")
        let win = try prepare([manifest], root: other, journal: journal, mac: false)
        precondition(win.macFiles == nil && !fm.fileExists(atPath: other.appendingPathComponent("Kit/Kit").path))
        try fm.createSymbolicLink(atPath: directory.appendingPathComponent("Old").path, withDestinationPath: "../")
        let rejects: [[(String, String?)]] = [
            [("Escape", "../out")], [("A", "B"), ("B", "A")], [("bad", "/tmp")],
            [("dangling", "missing")], [("Old/player", nil)], [("Kit/Kit", nil)],
            [("A", "B"), ("A/file", nil), ("B/file", nil)], [("../player", nil)], [("/player", nil)],
            [("Kit/Versions/Current", "Previous")], [("file", nil), ("file/child", nil)]
        ]
        for entries in rejects {
            do {
                _ = try prepare([parse(entries)], root: directory, journal: journal)
                preconditionFailure("invalid install layout")
            } catch SteamFileError.invalid { }
        }
        precondition(!fm.fileExists(atPath: root.appendingPathComponent("player").path))
    }

    static func testDLC(_ app: SteamAppInfo, in root: URL) throws {
        var info = app
        info.depots += [
            .init(depotID: 51, oslist: "windows", dlcAppID: 61, manifests: ["public": 1]),
            .init(depotID: 52, oslist: "macos", dlcAppID: 61, manifests: ["public": 2]),
            .init(depotID: 53, oslist: "windows", dlcAppID: 62, manifests: ["public": 3]),
            .init(depotID: 54, dlcAppID: 63, manifests: ["public": 4])
        ]
        let wanted: Set<UInt32> = [61, 62, 63]
        let offer = DeckMacDLC(info, mounted: [51: 1, 52: 2, 53: 3, 54: 4], language: "english")
        precondition(wanted.isSubset(of: offer.titles))
        precondition(offer.candidates[61] == [52] && offer.candidates[62] == nil && offer.candidates[63] == [54])
        let old = DeckMacDLC(info, mounted: [51: 1, 52: 3], language: nil)
        precondition(old.candidates[61] == nil && old.candidates[63] == nil)
        var split = info
        split.depots.append(.init(depotID: 55, oslist: "macos", dlcAppID: 61, manifests: ["public": 5]))
        let partial = DeckMacDLC(split, mounted: [52: 2], language: "schinese")
        precondition(partial.candidates[61] == nil)
        let request = SteamDLC.request(app: info, wanted: wanted, installed: [:], ownedApps: wanted, os: "macos")
        precondition(request.selected == [61, 63])
        precondition(SteamDLC.needingOwnInfo(app: info, candidates: wanted, os: "macos") == [62])
        let allowed = SteamDLC.request(app: info, wanted: wanted, installed: [:], ownedApps: [61], os: "macos")
        precondition(allowed.selected == [61])
        let depots = info.deckMacWithDLC.installDepots(including: request.selected, os: "macos")
        precondition(Set(depots.map(\.depotID)) == [44, 45, 52, 54])
        let library = root.appendingPathComponent("mac-dlc")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try AppManifestWriter.writeManifest(appID: 42, name: "Test", installDir: "Test", buildID: 123,
            steamID: 0, steamAppsPath: library.path,
            installedDepots: [.init(depotID: 44, manifestGID: 998), .init(depotID: 52, manifestGID: 2)],
            deckMac: true)
        try SteamDLCRecord.rewrite(appID: 42, steamApps: library, dropping: [52])
        let state = SteamDLCRecord.read(appID: 42, steamApps: library)
        precondition(state?.deckMac == true && state?.depots.map(\.depotID) == [44])
    }
}
