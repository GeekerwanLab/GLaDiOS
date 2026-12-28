// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

private final class RecordingTransport: EpicCloudTransport {
    var requests = 0
    var targets = [String]()
    var writes = [(path: String, data: Data)]()

    func list(app: String) async throws -> [EpicCloudObject] { fatalError() }
    func read(_ object: EpicCloudObject) async throws -> Data { fatalError() }

    func writeTargets(app: String, paths: [String]) async throws -> [EpicCloudObject] {
        requests += 1
        targets = paths
        return paths.reversed().map { EpicCloudObject(path: $0) }
    }

    func write(_ object: EpicCloudObject, data: Data) async throws {
        writes.append((object.path, data))
    }
}

@main enum EpicCloudUpload {
    static func main() async throws { try await check() }

    private static func check() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let config = EpicSaveConfig(folder: "saves", include: [], exclude: [])
        let files: [EpicSaveWriter.SaveFile] = [
            .init(path: "存档/last", data: Data([7, 8, 9])),
            .init(path: "z", data: Data()),
            .init(path: "a", data: Data([1, 2])),
            .init(path: "A", data: Data(repeating: 3, count: EpicSaveWriter.chunkSize + 1))
        ]
        // Use distinct local names so case-insensitive filesystems can exercise tied sort keys.
        let saves = try files.enumerated().map { index, file in
            let url = folder.appendingPathComponent(String(index))
            try file.data.write(to: url)
            return EpicDeviceSave(path: file.path, size: UInt64(file.data.count),
                                  sha: EpicSaveScan.hex(EpicCodec.sha1(file.data)), modified: stamp, url: url)
        }

        let sink = RecordingTransport()
        let result = try await EpicCloudSaves.upload(saves, app: "sample", accountID: "test",
                                                    config: config, transport: sink, date: stamp)
        precondition(sink.requests == 1 && sink.targets == sink.writes.map(\.path))
        precondition(sink.writes.count == 3 && sink.targets.last == "manifests/\(result.version).manifest")
        let manifest = try EpicManifest.parse(sink.writes[2].data)
        precondition(manifest.files.map(\.name) == ["a", "A", "z", "存档/last"])
        precondition(manifest.files.map(\.size) == [2, Int64(EpicSaveWriter.chunkSize) + 1, 0, 3])

        // Supply the actual random chunk IDs to the in-memory API for a byte-for-byte comparison.
        let ids = try sink.writes.dropLast().map { write in
            var reader = EpicReader(write.data.prefix(32))
            try reader.seek(16)
            let id = try reader.guid()
            return [id.a, id.b, id.c, id.d]
        }
        var iterator = ids.makeIterator()
        let reference = try EpicSaveWriter.package(files: files, appName: "sample", accountID: "test",
                                                    saveFolder: config.folder, date: stamp, guid: { iterator.next()! })
        precondition(result.files == files.count && result.version == reference.buildVersion)
        precondition(sink.writes.map(\.path) == reference.uploads.map(\.path))
        precondition(sink.writes.map(\.data) == reference.uploads.map(\.data))

        // Preserve caller-order preflight. The first input changed without changing size.
        // The file that would be packed first is missing, so reading in packed order would fail differently.
        try Data([7, 8, 0]).write(to: saves[0].url)
        try FileManager.default.removeItem(at: saves[2].url)
        let rejected = RecordingTransport()
        do {
            _ = try await EpicCloudSaves.upload(saves, app: "sample", accountID: "test",
                                                 config: config, transport: rejected, date: stamp)
            fatalError("A changed source file was accepted")
        } catch EpicContentError.invalid { }
        precondition(rejected.requests == 0 && rejected.writes.isEmpty)
        print("Epic save packaging, wire bytes and upload ordering passed")
    }
}
