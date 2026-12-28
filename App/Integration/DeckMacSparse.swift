// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
import Foundation
import CryptoKit
import Darwin

/// Read-only verification of APFS sparse holes in pinned game data files
/// against the exact Steam depot manifests. Only holes covered by matching
/// SHA-1 chunks (all-zero blocks, including partially allocated boundary
/// blocks) are accepted. No writes or file locks are performed at launch;
/// installs and repairs materialize physical blocks via DepotDownloader.
enum DeckMacSparse {
    enum Message {
        static func verifying(in language: DeckLanguage = .current) -> String {
            deckText("正在核验游戏资源…", "Verifying game resources…", in: language)
        }
        static func retrying(in language: DeckLanguage = .current) -> String {
            deckText("Steam 连接中断，正在重试…", "Steam disconnected. Retrying…", in: language)
        }
        static func connection(in language: DeckLanguage = .current) -> String {
            deckText("连接 Steam 超时或网络已中断。恢复联网后再点「开始游戏」核验稀疏文件。",
                     "Steam timed out or disconnected. Reconnect and tap Play to verify sparse files.",
                     in: language)
        }
        static func rateLimit(in language: DeckLanguage = .current) -> String {
            deckText("Steam 暂时限制了请求次数。请稍后再点「开始游戏」。",
                     "Steam is limiting requests. Wait a moment, then tap Play again.",
                     in: language)
        }
        static func mismatch(in language: DeckLanguage = .current) -> String {
            deckText("Mac 程序、动态库或资源与已适配版本不符。请在游戏选项中校验文件。",
                     "The Mac executable, libraries or resources don’t match a supported build. Verify files in Game Options.",
                     in: language)
        }
    }

    static func verify(_ files: [DeckMacJIT.SparseFile],
                       expectedDepots: [UInt32: UInt64],
                       manifests: [DepotManifest],
                       in directory: URL) throws -> Bool {
        guard !files.isEmpty, !expectedDepots.isEmpty,
              manifests.count == expectedDepots.count,
              Set(manifests.map(\.depotID)).count == expectedDepots.count,
              manifests.allSatisfy({ expectedDepots[$0.depotID] == $0.manifestGID && !$0.files.isEmpty }) else {
            return false
        }
        let wanted = Set(files.map(\.path))
        var index = [String: DepotManifest.FileEntry]()
        for manifest in manifests {
            for entry in manifest.files where wanted.contains(entry.filename) {
                guard !entry.isDirectory,
                      entry.flags & (0x200 | 0x20 | DepotManifest.customExecutableFlag) == 0,
                      entry.linkTarget == nil,
                      index.updateValue(entry, forKey: entry.filename) == nil else {
                    return false
                }
            }
        }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        var zeroHashes = [Int: Data]()

        for item in files {
            try Task.checkCancellation()
            guard !item.holes.isEmpty,
                  let entry = index[item.path],
                  entry.size == item.size,
                  let chunkIndex = DeckMacChunkIndex(
                    size: entry.size,
                    spans: entry.chunks.map { ($0.offset, $0.uncompressedSize) }
                  ) else {
                return false
            }
            let url = root.appendingPathComponent(item.path)
            guard DeckMacBundle.isRegularFile(url, under: root) else {
                return false
            }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                return false
            }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_size >= 0,
                  UInt64(info.st_size) == item.size else {
                return false
            }
            switch DeckMacJIT.sparseScan(fd: fd, size: info.st_size) {
            case .complete:
                continue
            case .invalid:
                return false
            case .holes(let liveHoles):
                var checkedChunks = Set<Int>()
                for hole in liveHoles {
                    guard hole.lowerBound < hole.upperBound,
                          let parts = chunkIndex.intersecting(
                            offset: hole.lowerBound,
                            length: hole.upperBound - hole.lowerBound
                          ),
                          !parts.isEmpty else {
                        return false
                    }
                    for part in parts where checkedChunks.insert(part).inserted {
                        try Task.checkCancellation()
                        let chunk = entry.chunks[part]
                        let length = Int(chunk.uncompressedSize)
                        guard chunk.sha.count == 20,
                              length > 0,
                              length <= 16 << 20,
                              chunk.offset <= item.size - UInt64(length) else {
                            return false
                        }
                        if chunk.offset >= hole.lowerBound && chunk.offset + UInt64(length) <= hole.upperBound {
                            let expectedZero: Data
                            if let cached = zeroHashes[length] {
                                expectedZero = cached
                            } else {
                                let computed = Data(Insecure.SHA1.hash(data: Data(count: length)))
                                if zeroHashes.count < 32 { zeroHashes[length] = computed }
                                expectedZero = computed
                            }
                            guard expectedZero == chunk.sha else {
                                return false
                            }
                        } else {
                            guard let data = readExact(fd: fd, offset: chunk.offset, length: length),
                                  Data(Insecure.SHA1.hash(data: data)) == chunk.sha else {
                                return false
                            }
                        }
                    }
                }
            }
        }

        return true
    }

    private static func readExact(fd: Int32, offset: UInt64, length: Int) -> Data? {
        guard let pos = off_t(exactly: offset), length > 0 else { return nil }
        var buffer = Data(count: length)
        let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var done = 0
            while done < length {
                let n = pread(fd, base + done, length - done, pos + off_t(done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                done += n
            }
            return true
        }
        return ok ? buffer : nil
    }
}
#endif
