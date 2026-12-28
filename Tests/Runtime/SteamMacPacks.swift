// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

extension SteamMacCheck {
    @MainActor static func testPacks(in root: URL) async throws {
        let secure = "https://cdn.example", edge = "http://regional.example"
        let origins = [secure, edge, edge + ".invalid", edge + ":81", edge + "/path", "file:///tmp"]
        let allowed: Set<String> = ["regional.example"]
        precondition(DeckMacStorage.chunkHosts(origins, auth: [edge: ""], regional: allowed) == [secure, edge])
        precondition(DeckMacStorage.chunkHosts(origins, auth: [edge: ""], regional: []) == [secure])
        precondition(DeckMacStorage.chunkHosts(origins, auth: [edge: "?private"], regional: allowed) == [secure])
        precondition(DeckMacStorage.chunkHosts(origins, auth: [:], regional: allowed) == [secure])
        let build = DeckMacPacks.build
        let directory = root.appendingPathComponent("common/packs")
        let journal = root.appendingPathComponent("downloading/\(build.appID)")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        try fm.createDirectory(at: journal, withIntermediateDirectories: true)
        let marker = journal.appendingPathComponent(DeckMacInstall.marker)
        try Data(DeckMacPacks.marker.utf8).write(to: marker)
        precondition((try? DeckMacStorage.choice(in: root)) == true)
        try Data("other".utf8).write(to: marker)
        precondition((try? DeckMacStorage.choice(in: root)) == nil)
        try Data().write(to: marker)
        precondition((try? DeckMacStorage.choice(in: root)) == false)
        try Data(DeckMacPacks.marker.utf8).write(to: marker)

        // Small synthetic chunks at the beginning of each sparse file.
        // The rest exercises Steam's actual large-file offsets and plans.
        let block = Data("game resource".utf8)
        let sha = Data(Insecure.SHA1.hash(data: block))
        // Keep the rest of this 150 GB fixture sparse. Its only non-zero
        // blocks are the tiny ones that exercise the actual writer.
        var hashForLength = [UInt64(block.count): sha]
        var manifest = DepotManifest(depotID: build.depotID, manifestGID: build.manifestID,
                                     creationTime: 0, totalUncompressedSize: DeckMacPacks.bytes,
                                     totalCompressedSize: 0)
        for (path, size) in DeckMacPacks.files.sorted(by: { $0.key < $1.key }) {
            var chunks = [DepotManifest.ChunkEntry]()
            var offset: UInt64 = 0
            while offset < size {
                let length = min(size - offset, chunks.count < 3 ? UInt64(block.count) : 8 << 20)
                if hashForLength[length] == nil {
                    let zeros = Data(repeating: 0, count: Int(length))
                    hashForLength[length] = Data(Insecure.SHA1.hash(data: zeros))
                }
                chunks.append(.init(sha: hashForLength[length]!, crc: 0, offset: offset, compressedSize: 5,
                                    uncompressedSize: UInt32(length)))
                offset += length
            }
            manifest.files.append(.init(filename: path, size: size, flags: 0, chunks: chunks))
        }
        var bad = manifest
        bad.files[0].chunks.removeFirst()
        precondition((try? DeckMacStorage.validate([bad])) == nil)
        precondition((try? DeckMacStorage.validate([manifest, manifest])) == nil)
        bad = manifest
        bad.files.removeLast()
        precondition((try? DeckMacStorage.validate([bad])) == nil)
        let prepared = try prepare([manifest], root: directory, journal: journal, onDemand: true)
        // The synthetic 8 MiB chunks round out far more than Steam's ~1 MiB
        // chunks. Still download under 6% of the logical volume bytes.
        precondition(prepared.totalUncompressed > 2 << 30 &&
                     prepared.totalUncompressed < DeckMacPacks.bytes * 6 / 100)
        precondition(prepared.totalUncompressed == prepared.remainingUncompressed)
        let base: Int64 = 6_142_828_312
        try AppManifestWriter.writeManifest(appID: build.appID, name: "Test", installDir: "packs",
            buildID: build.buildID, steamID: 0, sizeOnDisk: UInt64(base) + prepared.totalUncompressed,
            steamAppsPath: root.path, installedDepots: [.init(depotID: Int(build.depotID),
            manifestGID: build.manifestID, size: Int64(DeckMacPacks.bytes) + base)],
            deckMac: true, deckMacOnDemand: true)
        let id = Int(build.appID)
        precondition((try? DeckMacStorage.choice(in: root)) == true)
        precondition(SteamInstallFiles.sizeOnDisk(appID: id, steamApps: root) == base)
        try Data().write(to: marker)
        precondition((try? DeckMacStorage.choice(in: root)) == nil)
        try fm.removeItem(at: marker)
        precondition((try? DeckMacStorage.choice(in: root)) == true)
        let path = directory.appendingPathComponent(manifest.files[0].filename)
        precondition(!DeckMacJIT.complete(path, size: Int64(manifest.files[0].size)))
        let fd = open(path.path, O_RDONLY)
        precondition(fd >= 0)
        defer { close(fd) }
        let failed = try DeckMacStream(root: directory, manifest: manifest) { _, _ in throw URLError(.notConnectedToInternet) }
        precondition(failed.supply(0, offset: 0, length: 1) == EIO)
        do {
            try await failed.prepare { _ in }
            preconditionFailure("Missing data should require a connection")
        } catch let error as URLError { precondition(error.code == .notConnectedToInternet) }
        let wrong = try DeckMacStream(root: directory, manifest: manifest) { _, _ in
            Data(repeating: 1, count: block.count)
        }
        do {
            try await wrong.prepare { _ in }
            preconditionFailure("Bad starter data must not be cached")
        } catch let error as POSIXError { precondition(error.code == .EIO) }
        let canceled = Task {
            try await wrong.prepare { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do {
            try await canceled.value
            preconditionFailure("A canceled startup should not reach the game")
        } catch is CancellationError {}
        precondition(SteamInstallFiles.sizeOnDisk(appID: id, steamApps: root) == base)
        let startup = try DeckMacStream(root: directory, manifest: manifest) { _, _ in block }
        try await startup.prepare { progress in
            precondition(progress.checked <= progress.total && progress.received <= progress.checked)
            if progress.checked == progress.total {
                precondition(progress.received >= 28 * UInt64(block.count))
            }
        }
        try await failed.prepare { progress in precondition(progress.received == 0) }
        actor Attempts {
            var calls = 0
            func count() { calls += 1 }
        }
        let attempts = Attempts()
        let reader = try DeckMacStream(root: directory, manifest: manifest) { _, seed in
            await attempts.count()
            try await Task.sleep(nanoseconds: 35_000_000)
            return seed < 2 ? block : Data(repeating: 0, count: block.count)
        }
        precondition(reader.supply(28, offset: 0, length: 1) == EINVAL)
        precondition(reader.supply(0, offset: .max, length: 2) == EINVAL)
        let host = dlopen(nil, RTLD_NOW)
        let bind = unsafeBitCast(dlsym(host, "DeckBindSteamPacks")!, to: DeckMacStream.Bind.self)
        precondition(reader.bind(bind) && !reader.bind(bind))
        typealias Lookup = @convention(c) (UnsafePointer<CChar>) -> UnsafeRawPointer?
        typealias Pread = @convention(c) (Int32, UnsafeMutableRawPointer, Int, Int64) -> Int
        let lookup = unsafeBitCast(dlsym(host, "DeckPackImport")!, to: Lookup.self)
        let read = unsafeBitCast(lookup("pread")!, to: Pread.self)
        // The first block was warmed, the second is absent. Every
        // overlapping native call must see the same verified bytes.
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            var copy = Data(count: block.count)
            let n = copy.withUnsafeMutableBytes { read(fd, $0.baseAddress!, block.count, Int64(block.count)) }
            precondition(n == block.count && copy == block)
        }
        let count = await attempts.calls
        precondition(count == 1)
        var bytes = Data(count: block.count * 2)
        let got = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count, 0) }
        precondition(got == bytes.count && bytes == block + block)
        let allocated = SteamInstallFiles.sizeOnDisk(appID: id, steamApps: root)!
        precondition(allocated >= base + Int64(got) && allocated <= base + (1 << 20))
        precondition(failed.supply(0, offset: 0, length: UInt64(got)) == 0)
        let invalid = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress!, 1, Int64(got)) }
        precondition(invalid == -1 && errno == EIO)

        // Timing out a caller must not cancel the owner or poison a retry.
        // Coordinate via streams so this also works on slow build machines.
        let (started, notify) = AsyncStream<Void>.makeStream()
        let (gate, resume) = AsyncStream<Void>.makeStream()
        let shared = try DeckMacStream(root: directory, manifest: manifest) { _, _ in
            notify.finish()
            for await _ in gate {}
            return block
        }
        let missing = UInt64(got)
        precondition(shared.supply(0, offset: missing, length: 1, deadline: .now()) == ETIMEDOUT)
        let owner = Task.detached { shared.supply(0, offset: missing, length: 1) }
        for await _ in started {}
        precondition(shared.supply(0, offset: missing, length: 1, deadline: .now()) == ETIMEDOUT)
        resume.finish()
        let completed = await owner.value
        precondition(completed == 0 && shared.supply(0, offset: missing, length: 1) == 0)
        precondition(failed.supply(0, offset: missing, length: 1) == 0)

        // Reverse the deadlines. Hold the second chunk until the short
        // multi-chunk read returns. The longer read must finish that same
        // download, and a fresh reader must be able to use the stored bytes.
        let second = UInt64(block.count)
        let transfers = Attempts()
        let began = DispatchSemaphore(value: 0)
        let (held, release) = AsyncStream<Void>.makeStream()
        let handoff = try DeckMacStream(root: directory, manifest: manifest) { _, _ in
            await transfers.count()
            began.signal()
            for await _ in held {}
            try Task.checkCancellation()
            return block
        }
        let short = Task.detached {
            defer { release.finish() }
            return handoff.supply(1, offset: 0, length: second + 1, deadline: .now() + .milliseconds(500))
        }
        precondition(began.wait(timeout: .now() + 3) == .success)
        let longer = handoff.supply(1, offset: second, length: 1, deadline: .now() + 3)
        let first = await short.value
        let downloads = await transfers.calls
        precondition(first == ETIMEDOUT && longer == 0 && downloads == 1)
        precondition(failed.supply(1, offset: second, length: 1) == 0)

        // After a cold restart, damage at the same logical length must be
        // detected. A failed re-download must leave the chunk unverified.
        let damaged = try FileHandle(forWritingTo: path)
        try damaged.seek(toOffset: missing)
        try damaged.write(contentsOf: Data([0]))
        try damaged.close()
        let offline = try DeckMacStream(root: directory, manifest: manifest) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        precondition(offline.supply(0, offset: missing, length: 1) == EIO)
        precondition(wrong.supply(0, offset: missing, length: 1) == EIO)
        precondition(startup.supply(0, offset: missing, length: 1) == 0)
        precondition(offline.supply(0, offset: missing, length: 1) == 0)

        // External exclusive flock must not stall either a 200 ms custom
        // deadline or the default 16 s main-thread deadline in supply().
        let lockDir = root.appendingPathComponent("common/packs-lock")
        let lockJournal = root.appendingPathComponent("downloading/lock-\(build.appID)")
        try fm.createDirectory(at: lockDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lockJournal, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: lockDir)
            try? fm.removeItem(at: lockJournal)
        }
        _ = try prepare([manifest], root: lockDir, journal: lockJournal, onDemand: true)
        let lockPath = lockDir.appendingPathComponent(manifest.files[0].filename)
        let lockStream = try DeckMacStream(root: lockDir, manifest: manifest) { _, _ in block }
        let locked = DispatchSemaphore(value: 0)
        let releaseLock = DispatchSemaphore(value: 0)
        let lockerDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let holder = open(lockPath.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            precondition(holder >= 0)
            precondition(flock(holder, LOCK_EX | LOCK_NB) == 0)
            locked.signal()
            _ = releaseLock.wait(timeout: .now() + .seconds(2))
            precondition(flock(holder, LOCK_UN) == 0)
            close(holder)
            lockerDone.signal()
        }
        locked.wait()
        defer {
            releaseLock.signal()
            lockerDone.wait()
        }
        let customStart = DispatchTime.now()
        let customStatus: Int32 = DispatchQueue.global(qos: .userInitiated).sync {
            lockStream.supply(0, offset: UInt64(block.count), length: 1, deadline: customStart + .milliseconds(200))
        }
        let customElapsed = DispatchTime.now().uptimeNanoseconds - customStart.uptimeNanoseconds
        precondition(customStatus == 0 && customElapsed < 200_000_000,
                     "supply(200ms) blocked on external flock: status=\(customStatus) ns=\(customElapsed)")

        precondition(Thread.isMainThread)
        let mainStart = DispatchTime.now()
        let mainStatus = lockStream.supply(0, offset: UInt64(block.count * 2), length: 1)
        let mainElapsed = DispatchTime.now().uptimeNanoseconds - mainStart.uptimeNanoseconds
        precondition(mainStatus == 0 && mainElapsed < 1_000_000_000,
                     "main-thread supply blocked on external flock: status=\(mainStatus) ns=\(mainElapsed)")

        let checkFD = open(lockPath.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        precondition(checkFD >= 0)
        defer { close(checkFD) }
        var verifyBuf = Data(count: block.count * 2)
        let readCount = verifyBuf.withUnsafeMutableBytes { raw in
            pread(checkFD, raw.baseAddress!, raw.count, off_t(block.count))
        }
        precondition(readCount == block.count * 2 && verifyBuf == block + block)

        print("Steam packs: sparse install, startup, cancel, concurrent native reads, timeout, digest, local reuse, offline, flock deadlines and bad chunks passed")
    }
}
