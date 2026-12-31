// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Package and restore real saves without network or account access.
private final class MemoryCloud: EpicCloudTransport {
    var objects: [String: Data] = [:]
    var failOnRead: Int?

    func list(app: String) async throws -> [EpicCloudObject] {
        objects.keys.map { EpicCloudObject(path: $0) }
    }
    func writeTargets(app: String, paths: [String]) async throws -> [EpicCloudObject] {
        paths.map { EpicCloudObject(path: $0) }
    }
    func write(_ object: EpicCloudObject, data: Data) async throws {
        objects["fixture/" + object.path] = data
    }
    func read(_ object: EpicCloudObject) async throws -> Data {
        if let count = failOnRead {
            if count == 1 { throw EpicContentError.httpStatus(503) }
            failOnRead = count - 1
        }
        return objects[object.path]!
    }
}

@main enum EpicCloudProgress {
    @MainActor private final class Meter {
        var counts: [Int] = []
        func record(_ done: Int, _ total: Int) {
            precondition(done == counts.count && done <= total)
            counts.append(total)
        }
    }
    static func main() async throws { try await transfer() }

    private static func transfer() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let device = root.appendingPathComponent("device")
        let backup = root.appendingPathComponent("backup")
        try fm.createDirectory(at: device, withIntermediateDirectories: true)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        // Three files share two chunks. The manifest is also uploaded, and is
        // already read before download starts. Neither progress total counts files.
        let files = [Data(repeating: 9, count: EpicSaveWriter.chunkSize + 3), Data([1]), Data([2])]
        let saves = try files.enumerated().map { index, data in
            let name = "\(index).sav"
            let path = root.appendingPathComponent(name)
            try data.write(to: path)
            return EpicDeviceSave(path: name, size: UInt64(data.count), sha: EpicSaveScan.hex(EpicCodec.sha1(data)),
                                  modified: stamp, url: path)
        }
        let cloud = MemoryCloud()
        let upload = Meter()
        _ = try await EpicCloudSaves.upload(saves, app: "fixture", accountID: "test",
            config: EpicSaveConfig(folder: "saves", include: [], exclude: []), transport: cloud, date: stamp,
            progress: { upload.record($0, $1) })
        let sent = await upload.counts
        precondition(sent == [3, 3, 3, 3])
        let snapshot = try await EpicCloudSaves.latest(app: "fixture", transport: cloud)!
        let original = Data([77])
        let local = device.appendingPathComponent(saves[0].path)
        try original.write(to: local)
        let partial = Meter()
        cloud.failOnRead = 2
        do {
            _ = try await EpicCloudSaves.download(snapshot.snapshot, all: snapshot.all, into: device,
                backup: backup, transport: cloud, progress: { partial.record($0, $1) })
            preconditionFailure("Unexpected download success")
        } catch EpicContentError.httpStatus(503) {}
        let incomplete = await partial.counts
        let unchanged = try Data(contentsOf: local)
        precondition(incomplete == [2, 2] && unchanged == original)
        cloud.failOnRead = nil
        let download = Meter()
        _ = try await EpicCloudSaves.download(snapshot.snapshot, all: snapshot.all, into: device,
            backup: backup, transport: cloud, progress: { download.record($0, $1) })
        let received = await download.counts
        precondition(received == [2, 2, 2])
        for (save, expected) in zip(saves, files) {
            let data = try Data(contentsOf: device.appendingPathComponent(save.path))
            precondition(data == expected)
        }
        print("Epic upload, partial download, retry and verified chunk progress passed")
    }
}
