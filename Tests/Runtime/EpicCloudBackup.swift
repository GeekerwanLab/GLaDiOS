// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// Standalone host test with the restored EpicFormats.swift and EpicCloudSaves.swift.
import Darwin
import Foundation

private struct Memory: EpicCloudTransport {
    let objects: [String: Data]
    func list(app: String) async throws -> [EpicCloudObject] {
        objects.keys.sorted().map { EpicCloudObject(path: $0) }
    }
    var unavailable = false
    func read(_ object: EpicCloudObject) async throws -> Data {
        if unavailable { throw EpicContentError.httpStatus(503) }
        return objects[object.path]!
    }
    func writeTargets(app: String, paths: [String]) async throws -> [EpicCloudObject] { fatalError() }
    func write(_ object: EpicCloudObject, data: Data) async throws { fatalError() }
}

// This overload belongs only to the standalone host executable. Interleave an
// ordinary save at the first observation of the public backup.
private enum BackupProbe {
    @TaskLocal static var before: (@Sendable (String) -> Void)?
    @TaskLocal static var unreadable: URL?
}

// Inject the observed Cocoa error only for the specified file in this test task.
extension EpicCodec {
    static func sha1(of file: URL) throws -> Data {
        if file.path == BackupProbe.unreadable?.path { throw NSError(domain: NSCocoaErrorDomain, code: 513) }
        return try sha1(of: file, progress: { _ in })
    }
}

func fstatat(_ fd: Int32, _ path: String, _ info: UnsafeMutablePointer<stat>, _ flags: Int32) -> Int32 {
    BackupProbe.before?(path)
    return Darwin.fstatat(fd, path, info, flags)
}

private func save(_ text: String, _ file: URL) throws {
    try Data(text.utf8).write(to: file, options: .atomic)
}

private func read(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

@main @MainActor enum EpicCloudBackup {
    private static func archive(_ files: [EpicSaveWriter.SaveFile]) throws -> Memory {
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let package = try EpicSaveWriter.package(
            files: files,
            appName: "Fixture", accountID: "Fixture", saveFolder: "{UserDir}/Fixture",
            date: stamp, guid: { [1, 2, 3, 4] })
        return Memory(objects: Dictionary(uniqueKeysWithValues: package.uploads.map { ("test/" + $0.path, $0.data) }))
    }

    private static func checkConflict(_ error: EpicContentError) {
        let message = error.errorDescription ?? ""
        precondition(message.contains("backup") || message.contains("备份"))
        #if EPIC_BACKUP_LANGUAGE_TEST
        precondition(message.contains("备份") == DeckLanguage.isChinese)
        #endif
    }

    private static func checkNestedRestore(_ a: EpicSaveWriter.SaveFile) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let device = root.appendingPathComponent("Saves")
        let backup = root.appendingPathComponent("Backup")
        let first = device.appendingPathComponent("a.sav")
        let last = device.appendingPathComponent("z/slot.sav")
        let prior = backup.appendingPathComponent("a.sav")
        let parent = backup.appendingPathComponent("z")
        try fm.createDirectory(at: last.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: backup, withIntermediateDirectories: true)
        try save("oldA", first)
        try save("oldZ", last)
        try save("KEEP", parent)
        let remote = try archive([a, .init(path: "z/slot.sav", data: Data("netZ".utf8))])
        let latest = try await EpicCloudSaves.latest(app: "Fixture", transport: remote)!
        func restore(_ transport: Memory) async throws -> EpicDownloadResult {
            try await EpicCloudSaves.download(latest.snapshot, all: latest.all, into: device,
                                              backup: backup, transport: transport)
        }

        var offline = remote
        offline.unavailable = true
        do {
            _ = try await restore(offline)
            preconditionFailure("Expected a transport error")
        } catch EpicContentError.httpStatus(503) {}
        print("transport-error ok")

        do {
            _ = try await restore(remote)
            preconditionFailure("Expected a conflicting backup parent")
        } catch let error as EpicContentError {
            checkConflict(error)
            precondition(read(first) == "oldA" && read(last) == "oldZ" && read(prior) == nil)
        }
        print("changed-parent ok")

        try save("netZ", last)
        let result = try await restore(remote)
        precondition(result.backedUp == 1 && read(first) == "netA" && read(prior) == "oldA")
        let repeated = try await restore(remote)
        precondition(repeated.backedUp == 0 && read(last) == "netZ" && read(parent) == "KEEP")
        print("unchanged-parent ok")
    }

    static func main() async throws {
        let fm = FileManager.default
        let a = EpicSaveWriter.SaveFile(path: "a.sav", data: Data("netA".utf8))
        #if EPIC_BACKUP_LANGUAGE_TEST
        if CommandLine.arguments.contains("--switch") {
            DeckLanguage.select(.system)
            try await checkNestedRestore(a)
            DeckLanguage.select(DeckLanguage.isChinese ? .english : .chinese)
            _ = UserDefaults.standard.synchronize()
        }
        precondition(DeckLanguage.current != DeckLanguage.Preference.system.resolve(Locale.preferredLanguages))
        #endif
        try await checkNestedRestore(a)
        let cloud = try archive([a])
        let latest = try await EpicCloudSaves.latest(app: "Fixture", transport: cloud)!

        for mode in ["normal", "empty", "same", "retry", "different", "replace", "reuse-replace", "edit",
                     "symbolic", "overlap"] {
            let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let device = root.appendingPathComponent("Saves")
            let backup = root.appendingPathComponent("Backup")
            try fm.createDirectory(at: device, withIntermediateDirectories: true)
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            let source = device.appendingPathComponent("a.sav")
            let copy = backup.appendingPathComponent("a.sav")
            if mode != "empty" { try save(mode == "same" ? "netA" : "oldA", source) }
            if mode == "different" { try save("EDIT", copy) }
            if mode == "retry" || mode == "reuse-replace" { try save("oldA", copy) }
            if mode == "symbolic" { try fm.createSymbolicLink(atPath: copy.path, withDestinationPath: "../Saves/a.sav") }
            let held = mode == "retry" ? try FileHandle(forReadingFrom: copy) : nil
            let writer = mode == "retry" ? try FileHandle(forUpdating: source) : nil
            defer { try? held?.close(); try? writer?.close() }

            let reject = ["different", "replace", "reuse-replace", "edit", "symbolic", "overlap"].contains(mode)
            do {
                let result = try await BackupProbe.$before.withValue({ path in
                    guard path == copy.path, read(copy) == "oldA" else { return }
                    if mode == "replace" || mode == "reuse-replace" { try! save("EDIT", copy) }
                    if mode == "edit" { try! save("USER", source) }
                }) {
                    try await EpicCloudSaves.download(latest.snapshot, all: latest.all, into: device,
                                                      backup: mode == "overlap" ? device : backup, transport: cloud)
                }
                precondition(!reject && result.files == 1 && read(source) == "netA", mode)
                let needsCopy = mode != "same" && mode != "empty"
                precondition(result.backedUp == (needsCopy ? 1 : 0) && read(copy) == (needsCopy ? "oldA" : nil))
                if let held, let writer {
                    try writer.write(contentsOf: Data("USER".utf8))
                    precondition(read(copy) == "oldA" && read(source) == "netA")
                    var a = stat(), b = stat()
                    precondition(fstat(held.fileDescriptor, &a) == 0 && lstat(copy.path, &b) == 0 && a.st_ino == b.st_ino)
                }
            } catch let error as EpicContentError {
                checkConflict(error)
                precondition(reject && read(source) == (mode == "edit" ? "USER" : "oldA"), mode)
                if mode == "symbolic" {
                    let target = try fm.destinationOfSymbolicLink(atPath: copy.path)
                    precondition(target == "../Saves/a.sav" && read(copy) == "oldA")
                } else if mode != "overlap" {
                    precondition(read(copy) == (mode == "edit" ? "oldA" : "EDIT"), mode)
                }
            }
            print(mode, "ok")
        }

        // An existing backup can share the target inode or a different save slot.
        for mode in ["open-source", "other-slot"] {
            let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let device = root.appendingPathComponent("Saves")
            let backup = root.appendingPathComponent("Backup")
            let next = root.appendingPathComponent("Next")
            try fm.createDirectory(at: device, withIntermediateDirectories: true)
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            let source = device.appendingPathComponent("a.sav")
            let slot = device.appendingPathComponent("other.sav")
            let copy = backup.appendingPathComponent("a.sav")
            try save("oldA", source)
            if mode == "other-slot" { try save("oldA", slot) }
            try fm.linkItem(at: mode == "open-source" ? source : slot, to: copy)
            let held = mode == "open-source" ? try FileHandle(forUpdating: source) : nil
            do {
                _ = try await EpicCloudSaves.download(latest.snapshot, all: latest.all, into: device,
                                                       backup: backup, transport: cloud)
                preconditionFailure(mode)
            } catch let error as EpicContentError {
                checkConflict(error)
                precondition(read(source) == "oldA" && read(copy) == "oldA")
            }
            let result = try await EpicCloudSaves.download(latest.snapshot, all: latest.all, into: device,
                                                           backup: next, transport: cloud)
            let writer = try held ?? FileHandle(forUpdating: slot)
            try writer.write(contentsOf: Data("USER".utf8))
            try writer.close()
            precondition(result.backedUp == 1 && read(copy) == "USER")
            precondition(read(source) == "netA" && read(next.appendingPathComponent("a.sav")) == "oldA")
            print(mode, "ok")
        }

        let pair = try archive([a, .init(path: "z.sav", data: Data("netZ".utf8))])
        let batch = try await EpicCloudSaves.latest(app: "Fixture", transport: pair)!
        precondition(batch.snapshot.manifest.files.map(\.name) == ["a.sav", "z.sav"])
        for mode in ["second-conflict", "first-new", "second-link", "second-shared", "partial-retry",
                     "unreadable-first", "unreadable-second"] {
            let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: root) }
            let device = root.appendingPathComponent("Saves")
            let backup = root.appendingPathComponent("Backup")
            try fm.createDirectory(at: device, withIntermediateDirectories: true)
            try fm.createDirectory(at: backup, withIntermediateDirectories: true)
            let first = device.appendingPathComponent("a.sav")
            let last = device.appendingPathComponent("z.sav")
            let prior = backup.appendingPathComponent("a.sav")
            let copy = backup.appendingPathComponent("z.sav")
            let retry = mode == "partial-retry"
            if mode != "first-new" { try save(retry ? "netA" : "oldA", first) }
            if retry || mode == "unreadable-first" { try save("oldA", prior) }
            try save("oldZ", last)
            if mode == "second-link" { try fm.createSymbolicLink(at: copy, withDestinationURL: last) }
            else if mode == "second-shared" { try fm.linkItem(at: last, to: copy) }
            else { try save(retry || mode.hasPrefix("unreadable-") ? "oldZ" : "KEEP", copy) }

            if mode.hasPrefix("unreadable-") {
                do {
                    _ = try await BackupProbe.$unreadable.withValue(mode == "unreadable-first" ? prior : copy) {
                        try await EpicCloudSaves.download(batch.snapshot, all: batch.all, into: device,
                                                          backup: backup, transport: pair)
                    }
                    preconditionFailure(mode)
                } catch let error as EpicContentError {
                    checkConflict(error)
                    precondition(read(first) == "oldA" && read(last) == "oldZ" && read(copy) == "oldZ")
                    precondition(read(prior) == (mode == "unreadable-first" ? "oldA" : nil))
                }
                let recovered = try await EpicCloudSaves.download(batch.snapshot, all: batch.all, into: device,
                                                                  backup: backup, transport: pair)
                precondition(recovered.backedUp == 2 && read(first) == "netA" && read(last) == "netZ")
                precondition(read(prior) == "oldA" && read(copy) == "oldZ")
                print(mode, "ok")
                continue
            }

            do {
                let result = try await EpicCloudSaves.download(batch.snapshot, all: batch.all, into: device,
                                                               backup: backup, transport: pair)
                precondition(retry && result.files == 2 && result.backedUp == 1, mode)
                precondition(read(first) == "netA" && read(last) == "netZ", mode)
                precondition(read(prior) == "oldA" && read(copy) == "oldZ", mode)
            } catch let error as EpicContentError {
                checkConflict(error)
                precondition(!retry && read(first) == (mode == "first-new" ? nil : "oldA"), mode)
                precondition(read(last) == "oldZ" && read(prior) == nil, mode)
                precondition(read(copy) == (["second-link", "second-shared"].contains(mode) ? "oldZ" : "KEEP"), mode)
            }
            print(mode, "ok")
        }
    }
}
