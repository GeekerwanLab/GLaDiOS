// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation
import Darwin

/// Cloud.ClientGetAppQuotaUsage is read-only. The working set below is
/// local, so a lack of disk space must also restrict what we report.
struct DeckMacSaveLimit: Sendable {
    let bytes: UInt64
    let files: UInt32
    var used: UInt64 = 0
    var existing: UInt32 = 0

    static func request(_ app: UInt32) -> Data {
        var request = ProtobufEncoder()
        request.writeUInt32(fieldNumber: 1, value: app)
        return request.data
    }

    static func read(_ data: Data) throws -> Self? {
        guard data.count <= 1024 else { return nil }
        var decoder = ProtobufDecoder(data), values = [UInt32: UInt64]()
        while let tag = try decoder.readTag() {
            guard (1...4).contains(tag.fieldNumber) else {
                try decoder.skip(wireType: tag.wireType)
                continue
            }
            guard tag.wireType == .varint, values[tag.fieldNumber] == nil else { return nil }
            values[tag.fieldNumber] = try decoder.readVarint()
        }
        guard let bytes = values[4], bytes > 0, let files = UInt32(exactly: values[3] ?? 0), files > 0,
              let existing = UInt32(exactly: values[1] ?? 0) else { return nil }
        return Self(bytes: bytes, files: files, used: values[2] ?? 0, existing: existing)
    }
}

/// Only the verified DAVE build uses this directory. Copy existing device
/// saves once. Never pass the Steam prefix or a cloud credential to the guest.
/// The client has no upload API. Keep a previous version before overwriting.
final class DeckMacSaves: NSObject, @unchecked Sendable {
    private typealias Root = DeckFileRoot
    private typealias Snapshot = (data: Data, stamp: DeckFileStamp)
    private static let maxFile = 100 << 20
    private static let maxEntries = 1024
    private let directory: Int32
    private let limit: DeckMacSaveLimit?
    private let lock = NSLock()
    private var files: [String: String]
    private var preserved = Set<String>()

    // The guest can release its source buffer immediately. Keep at most
    // one maximum-size file in flight across all writes, in submission order.
    // Callback polling never waits for disk I/O or takes the directory lock.
    private struct Write {
        var result: Int32 = 0
        var notified = false
    }
    private let queue = DispatchQueue(label: "GLaDiOS.MacSaves", qos: .userInitiated)
    private let jobs = NSLock()
    private var writes = [UInt64: Write]()
    private var completed = [UInt64]()
    private var queuedBytes = 0
    private var lastCall: UInt64 = 0

    private init(directory: Int32, limit: DeckMacSaveLimit?, files: [String: String]) {
        self.directory = directory
        self.limit = limit
        self.files = files
    }

    deinit { close(directory) }

    static func openStore(documents: URL, support: URL, steam: URL, user: UInt64, app: UInt32,
                          limit: DeckMacSaveLimit?) throws -> DeckMacSaves {
        let account = String(user & 0xffff_ffff)
        guard app == 1868140, user != 0, account != "0", documents.isFileURL, support.isFileURL, steam.isFileURL,
              steam.path.hasPrefix(documents.path + "/") else { throw DeckFileError.path }
        let root = open(documents.path, Root.directoryFlags)
        guard root >= 0 else { throw DeckFileError.system }
        defer { close(root) }
        let library = open(support.path, Root.directoryFlags)
        guard library >= 0 else { throw DeckFileError.system }
        defer { close(library) }
        let prefix = String(steam.path.dropFirst(documents.path.count + 1))
        let source = try DeckFilePath(prefix + "/userdata/" + account + "/" + String(app) + "/remote")
        return try folder(root, ["GLaDiOS", "MacSaves", String(app)]) { game in
            try folder(library, ["com.nexon.dave", "SteamSData"]) { native in
                // This build reads its own account folder before it writes
                // via RemoteStorage. Without it the title can replace a
                // freshly imported autosave with a blank one.
                let hasNative = try Root.stamp(native, account) != nil
                if hasNative {
                    try Root.folder(native, account) { existing in
                        _ = try inventory(existing)
                        if try Root.stamp(game, account) == nil {
                            try seed(root: existing, source: .root, game: game, account: account)
                        }
                    }
                } else if try Root.stamp(game, account) == nil {
                    try seed(root: root, source: source, game: game, account: account)
                }
                return try Root.folder(game, account) { working in
                    let files = try inventory(working)
                    // An interrupted second copy is safe to retry. Never
                    // merge different accounts or overwrite a native folder.
                    if !hasNative {
                        try seed(root: working, source: .root, game: native, account: account)
                    }
                    let fd = openat(working, ".", Root.directoryFlags)
                    guard fd >= 0 else { throw DeckFileError.system }
                    return DeckMacSaves(directory: fd, limit: limit, files: files)
                }
            }
        }
    }

    private static func folder<T>(_ root: Int32, _ parts: ArraySlice<String>, _ body: (Int32) throws -> T) throws -> T {
        guard let first = parts.first else { return try body(root) }
        return try Root.folder(root, first, create: true) { try folder($0, parts.dropFirst(), body) }
    }

    /// Commit the initial snapshot by renaming the complete directory.
    /// A failed import must never turn an existing save into an empty slot.
    private static func seed(root: Int32, source: DeckFilePath, game: Int32, account: String) throws {
        let staging = ".import-" + UUID().uuidString
        guard mkdirat(game, staging, 0o700) == 0 else { throw DeckFileError.system }
        var added = [String]()
        do {
            try Root.folder(game, staging) { output in
                func copy(_ folder: Int32, _ components: ArraySlice<String>) throws {
                    if let next = components.first {
                        guard try Root.stamp(folder, next) != nil else { return }
                        try Root.folder(folder, next) { try copy($0, components.dropFirst()) }
                        return
                    }
                    let sources = try inventory(folder)
                    var stamps = [String: DeckFileStamp]()
                    for name in sources.values {
                        guard let stamp = try Root.stamp(folder, name) else { throw DeckFileError.changed }
                        stamps[name] = stamp
                    }
                    for (name, stamp) in stamps {
                        try Task.checkCancellation()
                        let item = try read(folder, name)
                        guard item.stamp == stamp else { throw DeckFileError.changed }
                        try replace(output, name, item.data, modified: item.stamp)
                        added.append(name)
                    }
                    // Automatic sync can still be finishing as the user
                    // taps Play. Never commit a mix of two save sets.
                    guard try inventory(folder) == sources else { throw DeckFileError.changed }
                    for (name, stamp) in stamps {
                        guard try Root.stamp(folder, name) == stamp else { throw DeckFileError.changed }
                    }
                }
                try copy(root, source.parts[...])
            }
            try Task.checkCancellation()
            guard renameatx_np(game, staging, game, account, UInt32(RENAME_EXCL)) == 0 else { throw DeckFileError.system }
        } catch {
            try? Root.folder(game, staging) { fd in for name in added { unlinkat(fd, name, 0) } }
            unlinkat(game, staging, AT_REMOVEDIR)
            throw error
        }
    }

    private static func allowed(_ name: String) -> Bool {
        guard (10...160).contains(name.utf8.count), name.lowercased().hasSuffix(".sav") else { return false }
        let stem = name.dropLast(4)
        return stem.lowercased().hasPrefix("gamesave_") && stem.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || $0 == 45
        }
    }

    private static func inventory(_ directory: Int32) throws -> [String: String] {
        var index = [String: String]()
        for name in try Root.names(directory, limit: maxEntries + 16) where allowed(name) {
            guard let item = try Root.stamp(directory, name), !item.directory, (0...Int64(maxFile)).contains(item.size),
                  index.count < maxEntries, index.updateValue(name, forKey: name.lowercased()) == nil else {
                throw DeckFileError.unsupported
            }
        }
        return index
    }

    private static func read(_ directory: Int32, _ name: String) throws -> Snapshot {
        let fd = openat(directory, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw DeckFileError.system }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let stamp = try DeckFileStamp.read(fd)
        guard !stamp.directory, (0...Int64(maxFile)).contains(stamp.size) else { throw DeckFileError.limit }
        let bytes = try file.read(upToCount: Int(stamp.size)) ?? Data()
        guard bytes.count == stamp.size, try DeckFileStamp.read(fd) == stamp else { throw DeckFileError.changed }
        return (bytes, stamp)
    }

    private static func replace(_ directory: Int32, _ name: String, _ bytes: Data,
                                modified: DeckFileStamp? = nil, replacing: DeckFileStamp? = nil) throws {
        guard replacing?.directory != true else { throw DeckFileError.unsupported }
        let temp = ".write-" + UUID().uuidString
        let fd = openat(directory, temp, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_EXCL, 0o600)
        guard fd >= 0 else { throw DeckFileError.system }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); unlinkat(directory, temp, 0) }
        try file.write(contentsOf: bytes)
        if let modified {
            // GetFileTimestamp must report the original save date.
            let time = timespec(tv_sec: modified.seconds, tv_nsec: modified.nanos)
            guard futimens(fd, [time, time]) == 0 else { throw DeckFileError.system }
        }
        try file.synchronize()
        guard try Root.stamp(directory, name) == replacing else { throw DeckFileError.changed }
        let flags = replacing == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(directory, temp, directory, name, flags) == 0 else { throw DeckFileError.system }
    }

    private func space() throws -> (UInt64, UInt64) {
        guard let free = Root.free(directory), free >= 0 else { throw DeckFileError.storage }
        var used: UInt64 = 0
        for name in files.values {
            guard let item = try Root.stamp(directory, name), !item.directory,
                  (0...Int64(Self.maxFile)).contains(item.size) else { throw DeckFileError.changed }
            used += UInt64(item.size)
        }
        let total = limit?.bytes ?? (UInt64(free) + used)
        let committed = min(total, max(used, limit?.used ?? 0))
        return (total, min(UInt64(free), total - committed))
    }

    @objc var quota: [NSNumber]? {
        lock.lock()
        defer { lock.unlock() }
        guard let (total, free) = try? space() else { return nil }
        return [NSNumber(value: total), NSNumber(value: free)]
    }

    @objc var count: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return Int32(files.count)
    }

    @objc func name(_ index: Int32) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0 && index < files.count else { return nil }
        return files.values.sorted()[Int(index)]
    }

    private func metadata(_ name: String) -> DeckFileStamp? {
        lock.lock()
        defer { lock.unlock() }
        guard Self.allowed(name), let path = files[name.lowercased()],
              let file = try? Root.stamp(directory, path), !file.directory, (0...Int64(Self.maxFile)).contains(file.size)
        else { return nil }
        return file
    }

    @objc func size(_ name: String) -> Int32 { metadata(name).map { Int32($0.size) } ?? -1 }
    @objc func timestamp(_ name: String) -> Int64 { Int64(metadata(name)?.seconds ?? 0) }

    @objc func load(_ name: String) -> Data? {
        flush()
        lock.lock()
        defer { lock.unlock() }
        guard Self.allowed(name), let path = files[name.lowercased()] else { return nil }
        return try? Self.read(directory, path).data
    }

    private func preserve(_ name: String, _ old: Snapshot) throws {
        let key = name.lowercased()
        guard !preserved.contains(key) else { return }
        try Root.folder(directory, "Previous", create: true) { fd in
            try Self.replace(fd, name, old.data, modified: old.stamp, replacing: Root.stamp(fd, name))
        }
        preserved.insert(key)
    }

    @objc func submit(_ name: String, data: Data) -> UInt64 {
        guard Self.allowed(name), !data.isEmpty, data.count <= Self.maxFile else { return 0 }
        jobs.lock()
        defer { jobs.unlock() }
        guard data.count <= Self.maxFile - queuedBytes, lastCall < UInt64.max else { return 0 }
        if writes.count >= 128 {
            // The caller may ignore completion notifications. Only recycle
            // an old, completed result after dispatch has seen it.
            guard let oldest = writes.compactMap({ $0.value.notified ? $0.key : nil }).min() else { return 0 }
            writes.removeValue(forKey: oldest)
        }
        lastCall += 1
        let call = lastCall
        writes[call] = Write()
        queuedBytes += data.count
        queue.async { [self] in
            let saved = write(name, data: data)
            if !saved { SteamLog.event("[mac] local save write failed") }
            jobs.lock()
            queuedBytes -= data.count
            writes[call]?.result = saved ? 1 : 2
            completed.append(call)
            jobs.unlock()
        }
        return call
    }

    @objc func completedWrite() -> UInt64 {
        jobs.lock()
        defer { jobs.unlock() }
        guard !completed.isEmpty else { return 0 }
        let call = completed.removeFirst()
        writes[call]?.notified = true
        return call
    }

    // -1 means unknown or already consumed. Zero is pending. Positive
    // values are the actual EResult of the local storage operation.
    @objc func writeResult(_ call: UInt64, consume: Bool) -> Int32 {
        jobs.lock()
        defer { jobs.unlock() }
        guard let op = writes[call] else { return -1 }
        if consume && op.result > 0 {
            if !op.notified { completed.removeAll { $0 == call } }
            writes.removeValue(forKey: call)
        }
        return op.result
    }

    @objc func flush() { queue.sync {} }

    @objc func store(_ name: String, data: Data) -> Bool {
        flush()
        return write(name, data: data)
    }

    private func write(_ name: String, data: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard Self.allowed(name), !data.isEmpty, data.count <= Self.maxFile else { return false }
        let key = name.lowercased()
        do {
            let previous = files[key]
            let old = try previous.map { try Self.read(directory, $0) }
            if old?.data == data { return true }
            let (_, available) = try space()
            guard data.count <= available + UInt64(old?.data.count ?? 0) else { return false }
            if let previous, let old {
                try preserve(previous, old)
            } else {
                guard files.count < Self.maxEntries, try Root.stamp(directory, name) == nil else { return false }
                if let limit, max(limit.existing, UInt32(files.count)) >= limit.files { return false }
            }
            let path = previous ?? name
            try Self.replace(directory, path, data, replacing: old?.stamp)
            files[key] = path
            return true
        } catch { return false }
    }

    @objc func remove(_ name: String) -> Bool {
        flush()
        lock.lock()
        defer { lock.unlock() }
        guard Self.allowed(name), let path = files[name.lowercased()] else { return false }
        do {
            let old = try Self.read(directory, path)
            try preserve(path, old)
            guard try Root.stamp(directory, path) == old.stamp else { return false }
            guard unlinkat(directory, path, 0) == 0 else { return false }
            files.removeValue(forKey: name.lowercased())
            return true
        } catch { return false }
    }
}
#endif
