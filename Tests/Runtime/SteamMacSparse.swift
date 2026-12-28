// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import CryptoKit
import Darwin
import Foundation

extension SteamMacCheck {
    @MainActor static func testSparse(in root: URL) throws {
        let fm = FileManager.default
        let dir = root.appendingPathComponent("sparse-test")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }
        func writeSlice(_ fd: Int32, data: Data, at offset: UInt64) {
            data.withUnsafeBytes { raw in
                var done = 0
                while done < data.count {
                    let n = pwrite(fd, raw.baseAddress! + done, data.count - done, off_t(offset) + off_t(done))
                    precondition(n > 0)
                    done += n
                }
            }
        }
        func makeFile(_ name: String, size: UInt64, writes: [(UInt64, Data)], holes: [Range<UInt64>]) -> URL {
            let url = dir.appendingPathComponent(name)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
            precondition(fd >= 0)
            defer { close(fd) }
            precondition(ftruncate(fd, off_t(size)) == 0)
            for (offset, data) in writes { writeSlice(fd, data: data, at: offset) }
            // macOS APFS coalesces small dirty holes on close() unless punched explicitly.
            for hole in holes {
                var spec = fpunchhole_t(fp_flags: 0, reserved: 0,
                                        fp_offset: off_t(hole.lowerBound),
                                        fp_length: off_t(hole.upperBound - hole.lowerBound))
                precondition(fcntl(fd, F_PUNCHHOLE, &spec) == 0, "F_PUNCHHOLE failed errno=\(errno)")
            }
            return url
        }
        func makeManifest(depot: UInt32, gid: UInt64, files: [DepotManifest.FileEntry]) -> DepotManifest {
            var m = DepotManifest(depotID: depot, manifestGID: gid, creationTime: 0,
                                  totalUncompressedSize: files.reduce(0) { $0 + $1.size },
                                  totalCompressedSize: 0)
            m.files = files
            return m
        }
        func chunk(_ data: Data, at offset: UInt64) -> DepotManifest.ChunkEntry {
            .init(sha: sha1(data), crc: 0, offset: offset, compressedSize: 1,
                  uncompressedSize: UInt32(data.count))
        }

        // ---- 1. Test real restored DepotDownloader.checkFile ----
        let block = 16_384
        let fileSize = UInt64(block * 10)
        // Chunk layout modeling real BG3 VirtualTextures_1.pak:
        // c0: [0, 16384) non-zero data (allocated)
        // c1: [16384, 32768) non-zero data (allocated)
        // c2: [32768, 36864) non-zero data (partial lead into block 2, allocating block 2)
        // c3: [36864, 65536) all-zero chunk (partial block 2 allocated + block 3 is a HOLE!)
        // c4: [65536, 81920) all-zero chunk (wholly inside hole block 4!)
        // c5: [81920, 98304) all-zero chunk (block 5 allocated)
        // c6: [98304, 114688) all-zero chunk (block 6 is a HOLE, trailing edge of chunk)
        // c7: [114688, 122880) all-zero chunk (block 7 partial leading edge written by c8)
        // c8: [122880, 147456) non-zero data (blocks 7..8 allocated)
        // c9: [147456, 163840) all-zero chunk (block 9 is a HOLE at EOF)
        let d0 = Data(repeating: 0x11, count: block)
        let d1 = Data(repeating: 0x22, count: block)
        let d2 = Data(repeating: 0x33, count: 4096)
        let z3 = Data(count: block * 2 - 4096)
        let z4 = Data(count: block)
        let z5 = Data(count: block)
        let z6 = Data(count: block)
        let z7 = Data(count: 8192)
        let d8 = Data(repeating: 0x44, count: 8192 + block)
        let z9 = Data(count: block)
        let chunks: [DepotManifest.ChunkEntry] = [
            chunk(d0, at: 0),
            chunk(d1, at: UInt64(block)),
            chunk(d2, at: UInt64(block * 2)),
            chunk(z3, at: UInt64(block * 2 + 4096)),
            chunk(z4, at: UInt64(block * 4)),
            chunk(z5, at: UInt64(block * 5)),
            chunk(z6, at: UInt64(block * 6)),
            chunk(z7, at: UInt64(block * 7)),
            chunk(d8, at: UInt64(block * 7 + 8192)),
            chunk(z9, at: UInt64(block * 9)),
        ]
        var blk2 = Data(count: block)
        blk2.replaceSubrange(0..<4096, with: d2)
        var blk7 = Data(count: block)
        blk7.replaceSubrange(8192..<block, with: d8.prefix(8192))
        let blk8 = Data(d8.dropFirst(8192))
        let expectedHoles: [Range<UInt64>] = [
            UInt64(block * 3)..<UInt64(block * 5),
            UInt64(block * 6)..<UInt64(block * 7),
            UInt64(block * 9)..<UInt64(block * 10),
        ]
        let sparseFileURL = makeFile("partial.pak", size: fileSize, writes: [
            (0, d0),
            (UInt64(block), d1),
            (UInt64(block * 2), blk2),
            (UInt64(block * 5), z5),
            (UInt64(block * 7), blk7),
            (UInt64(block * 8), blk8),
        ], holes: expectedHoles)
        let holes = DeckMacJIT.sparseScan(sparseFileURL, size: Int64(fileSize))
        precondition(holes == .holes(expectedHoles), "unexpected holes: \(holes)")

        let checked = try DepotDownloader.checkFile(sparseFileURL.path, chunks: chunks)
        precondition(checked == [true, true, true, false, false, true, false, true, true, false],
                     "checkFile mismatch: \(checked)")

        // Unsorted chunk list must produce the exact same per-chunk decisions.
        let reversed = try DepotDownloader.checkFile(sparseFileURL.path, chunks: Array(chunks.reversed()))
        precondition(reversed == Array(checked.reversed()), "unsorted checkFile mismatch: \(reversed)")

        // A chunk spanning completely across an internal hole must be rejected.
        let spanning = chunk(Data(z5 + z6 + z7), at: UInt64(block * 5))
        let spanningResult = try DepotDownloader.checkFile(sparseFileURL.path, chunks: [spanning])
        precondition(spanningResult == [false])

        // Trailing chunk extending past EOF must be rejected.
        let pastEOF = chunk(Data(count: block), at: fileSize - 8192)
        let pastEOFResult = try DepotDownloader.checkFile(sparseFileURL.path, chunks: [pastEOF])
        precondition(pastEOFResult == [false])

        // ---- 2. Test read-only DeckMacSparse.verify (single-depot & multi-depot) ----
        let entry1 = DepotManifest.FileEntry(filename: "partial.pak", size: fileSize, flags: 0, chunks: chunks)
        let sparse1 = DeckMacJIT.SparseFile(path: "partial.pak", size: fileSize, holes: expectedHoles)
        let fullData = d0 + d1 + d2 + z3 + z4 + z5 + z6 + z7 + d8 + z9
        precondition(UInt64(fullData.count) == fileSize)

        let manifest1 = makeManifest(depot: 100, gid: 1001, files: [entry1])
        let singleOK = try DeckMacSparse.verify([sparse1], expectedDepots: [100: 1001],
                                                manifests: [manifest1], in: dir)
        precondition(singleOK)
        precondition(!DeckMacJIT.complete(sparseFileURL, size: Int64(fileSize)))

        // Multi-depot read-only verification accepts both files without modifying holes.
        let file2URL = makeFile("other/second.bin", size: UInt64(block * 2),
                                writes: [(0, Data(repeating: 0x55, count: block))],
                                holes: [UInt64(block)..<UInt64(block * 2)])
        let entry2 = DepotManifest.FileEntry(filename: "other/second.bin", size: UInt64(block * 2), flags: 0,
                                             chunks: [chunk(Data(repeating: 0x55, count: block), at: 0),
                                                      chunk(Data(count: block), at: UInt64(block))])
        let sparse2 = DeckMacJIT.SparseFile(path: "other/second.bin", size: UInt64(block * 2),
                                            holes: [UInt64(block)..<UInt64(block * 2)])
        let manifest2 = makeManifest(depot: 200, gid: 2002, files: [entry2])
        let bothOK = try DeckMacSparse.verify([sparse1, sparse2], expectedDepots: [100: 1001, 200: 2002],
                                              manifests: [manifest1, manifest2], in: dir)
        precondition(bothOK)
        precondition(!DeckMacJIT.complete(sparseFileURL, size: Int64(fileSize)))
        precondition(!DeckMacJIT.complete(file2URL, size: Int64(block * 2)))
        let actualFull1 = try Data(contentsOf: sparseFileURL)
        let actualFull2 = try Data(contentsOf: file2URL)
        precondition(actualFull1 == fullData)
        precondition(actualFull2 == Data(repeating: 0x55, count: block) + Data(count: block))

        // After an external repair writes physical zero blocks, checkFile accepts every chunk.
        let repairFD = open(sparseFileURL.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        precondition(repairFD >= 0)
        for hole in expectedHoles {
            writeSlice(repairFD, data: Data(count: Int(hole.upperBound - hole.lowerBound)), at: hole.lowerBound)
        }
        close(repairFD)
        let after = try DepotDownloader.checkFile(sparseFileURL.path, chunks: chunks)
        precondition(after.allSatisfy { $0 }, "expected all chunks true after repair write: \(after)")

        // ---- 3. Negative cases ----
        // Non-zero chunk missing in hole must be rejected.
        let nonZeroMissing = makeFile("nonzero.pak", size: UInt64(block * 2),
                                      writes: [(0, Data(repeating: 0xAA, count: block))],
                                      holes: [UInt64(block)..<UInt64(block * 2)])
        let nzEntry = DepotManifest.FileEntry(
            filename: "nonzero.pak", size: UInt64(block * 2), flags: 0,
            chunks: [chunk(Data(repeating: 0xAA, count: block), at: 0),
                     chunk(Data(repeating: 0xBB, count: block), at: UInt64(block))]
        )
        let nzSparse = DeckMacJIT.SparseFile(path: "nonzero.pak", size: UInt64(block * 2),
                                             holes: [UInt64(block)..<UInt64(block * 2)])
        let nzOK = try DeckMacSparse.verify([nzSparse], expectedDepots: [100: 1001],
                                            manifests: [makeManifest(depot: 100, gid: 1001, files: [nzEntry])],
                                            in: dir)
        precondition(!nzOK)
        precondition(!DeckMacJIT.complete(nonZeroMissing, size: Int64(block * 2)))

        // Corrupted edge byte on a partially-overlapping zero chunk must be rejected.
        var badBlk2InC3 = blk2
        badBlk2InC3[4096] = 0x77
        let corruptC3URL = makeFile("corrupt-c3.pak", size: fileSize, writes: [
            (0, d0), (UInt64(block), d1), (UInt64(block * 2), badBlk2InC3),
            (UInt64(block * 5), z5), (UInt64(block * 7), blk7), (UInt64(block * 8), blk8),
        ], holes: expectedHoles)
        let corruptC3Entry = DepotManifest.FileEntry(filename: "corrupt-c3.pak", size: fileSize, flags: 0, chunks: chunks)
        let corruptC3Sparse = DeckMacJIT.SparseFile(path: "corrupt-c3.pak", size: fileSize, holes: expectedHoles)
        let corruptOK = try DeckMacSparse.verify([corruptC3Sparse], expectedDepots: [100: 1001],
                                                 manifests: [makeManifest(depot: 100, gid: 1001, files: [corruptC3Entry])],
                                                 in: dir)
        precondition(!corruptOK)
        precondition(!DeckMacJIT.complete(corruptC3URL, size: Int64(fileSize)))

        // Wrong depot ID, wrong manifest GID, missing depot, duplicate filename, symlink flag, wrong size.
        let roFile = makeFile("readonly.pak", size: UInt64(block * 2),
                              writes: [(0, Data(repeating: 0x66, count: block))],
                              holes: [UInt64(block)..<UInt64(block * 2)])
        let roEntry = DepotManifest.FileEntry(
            filename: "readonly.pak", size: UInt64(block * 2), flags: 0,
            chunks: [chunk(Data(repeating: 0x66, count: block), at: 0),
                     chunk(Data(count: block), at: UInt64(block))]
        )
        let roSparse = DeckMacJIT.SparseFile(path: "readonly.pak", size: UInt64(block * 2),
                                             holes: [UInt64(block)..<UInt64(block * 2)])
        let roManifest = makeManifest(depot: 100, gid: 1001, files: [roEntry])
        let wrongDepot = try DeckMacSparse.verify([roSparse], expectedDepots: [999: 1001], manifests: [roManifest], in: dir)
        precondition(!wrongDepot)
        let wrongGID = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 9999], manifests: [roManifest], in: dir)
        precondition(!wrongGID)
        let missingDepot = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001, 200: 2002], manifests: [roManifest], in: dir)
        precondition(!missingDepot)
        let dupManifest = makeManifest(depot: 200, gid: 2002, files: [roEntry])
        let dupOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001, 200: 2002],
                                             manifests: [roManifest, dupManifest], in: dir)
        precondition(!dupOK)
        let linkEntry = DepotManifest.FileEntry(filename: "readonly.pak", size: UInt64(block * 2),
                                                flags: 0x200, linkTarget: "other", chunks: roEntry.chunks)
        let linkOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001],
                                              manifests: [makeManifest(depot: 100, gid: 1001, files: [linkEntry])],
                                              in: dir)
        precondition(!linkOK)
        let shortEntry = DepotManifest.FileEntry(filename: "readonly.pak", size: UInt64(block), flags: 0,
                                                 chunks: [chunk(Data(repeating: 0x66, count: block), at: 0)])
        let shortOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001],
                                               manifests: [makeManifest(depot: 100, gid: 1001, files: [shortEntry])],
                                               in: dir)
        precondition(!shortOK)
        let badPartition = DepotManifest.FileEntry(filename: "readonly.pak", size: UInt64(block * 2), flags: 0,
                                                   chunks: [chunk(Data(repeating: 0x66, count: block), at: 0)])
        let badPartOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001],
                                                 manifests: [makeManifest(depot: 100, gid: 1001, files: [badPartition])],
                                                 in: dir)
        precondition(!badPartOK)

        // Hardlink (st_nlink == 2) verifies read-only and stays sparse.
        let hardlink = dir.appendingPathComponent("readonly-hardlink.pak")
        precondition(link(roFile.path, hardlink.path) == 0)
        let hardOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001],
                                              manifests: [roManifest], in: dir)
        precondition(hardOK)
        precondition(!DeckMacJIT.complete(roFile, size: Int64(block * 2)))
        try fm.removeItem(at: hardlink)

        // Read-only file (0o444) verifies read-only and stays sparse.
        precondition(chmod(roFile.path, 0o444) == 0)
        defer { _ = chmod(roFile.path, 0o644) }
        let roOK = try DeckMacSparse.verify([roSparse], expectedDepots: [100: 1001],
                                            manifests: [roManifest], in: dir)
        precondition(roOK)
        precondition(!DeckMacJIT.complete(roFile, size: Int64(block * 2)))

        // All-or-nothing check: if one file fails verification, verify returns false and leaves sibling sparse.
        let validSibling = makeFile("valid-sibling.pak", size: UInt64(block * 2),
                                    writes: [(0, Data(repeating: 0x77, count: block))],
                                    holes: [UInt64(block)..<UInt64(block * 2)])
        let validEntry = DepotManifest.FileEntry(
            filename: "valid-sibling.pak", size: UInt64(block * 2), flags: 0,
            chunks: [chunk(Data(repeating: 0x77, count: block), at: 0),
                     chunk(Data(count: block), at: UInt64(block))]
        )
        let validSparse = DeckMacJIT.SparseFile(path: "valid-sibling.pak", size: UInt64(block * 2),
                                                holes: [UInt64(block)..<UInt64(block * 2)])
        let mixedManifest = makeManifest(depot: 100, gid: 1001, files: [validEntry, nzEntry])
        let mixedOK = try DeckMacSparse.verify([validSparse, nzSparse], expectedDepots: [100: 1001],
                                               manifests: [mixedManifest], in: dir)
        precondition(!mixedOK)
        precondition(!DeckMacJIT.complete(validSibling, size: Int64(block * 2)))

        // ---- 4. 60 MiB APFS ordinary non-flock write regressions (64 KiB & 192 KiB) ----
        let oneMiB = 1 << 20
        let largeSize = UInt64(60 * oneMiB)
        let head1MiB = Data(repeating: 0x3A, count: oneMiB)
        let zero1MiB = Data(count: oneMiB)
        let zero1MiBChunkSHA = sha1(zero1MiB)
        let largeHole = UInt64(oneMiB)..<largeSize
        var largeChunks: [DepotManifest.ChunkEntry] = [chunk(head1MiB, at: 0)]
        for i in 1..<60 {
            largeChunks.append(.init(sha: zero1MiBChunkSHA, crc: 0, offset: UInt64(i * oneMiB),
                                     compressedSize: 1, uncompressedSize: UInt32(oneMiB)))
        }

        func patternData(byteCount: Int, seed: UInt8) -> Data {
            var bytes = [UInt8](repeating: 0, count: byteCount)
            for i in 0..<byteCount {
                let value = UInt8((i ^ (i >> 8) ^ Int(seed)) & 0xFF)
                bytes[i] = value == 0 ? 0x5A : value
            }
            return Data(bytes)
        }
        func readSlice(_ url: URL, offset: UInt64, count: Int) -> Data {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            precondition(fd >= 0)
            defer { close(fd) }
            var data = Data(count: count)
            data.withUnsafeMutableBytes { raw in
                var done = 0
                while done < count {
                    let n = pread(fd, raw.baseAddress! + done, count - done, off_t(offset) + off_t(done))
                    precondition(n > 0)
                    done += n
                }
            }
            return data
        }
        let ordinaryWrite: @Sendable (URL, Data, UInt64) -> Void = { url, data, offset in
            let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            precondition(fd >= 0)
            defer { close(fd) }
            data.withUnsafeBytes { raw in
                var done = 0
                while done < data.count {
                    let n = pwrite(fd, raw.baseAddress! + done, data.count - done, off_t(offset) + off_t(done))
                    precondition(n > 0)
                    done += n
                }
            }
        }

        // Control: untouched 60 MiB sparse file verifies read-only without changing mtime or blocks.
        let largeCtrlName = "large-60m-control.pak"
        let largeCtrlURL = makeFile(largeCtrlName, size: largeSize, writes: [(0, head1MiB)], holes: [largeHole])
        var beforeCtrl = stat()
        precondition(lstat(largeCtrlURL.path, &beforeCtrl) == 0)
        let largeCtrlEntry = DepotManifest.FileEntry(filename: largeCtrlName, size: largeSize, flags: 0, chunks: largeChunks)
        let largeCtrlSparse = DeckMacJIT.SparseFile(path: largeCtrlName, size: largeSize, holes: [largeHole])
        let largeCtrlOK = try DeckMacSparse.verify([largeCtrlSparse], expectedDepots: [100: 1001],
                                                   manifests: [makeManifest(depot: 100, gid: 1001, files: [largeCtrlEntry])],
                                                   in: dir)
        precondition(largeCtrlOK)
        var afterCtrl = stat()
        precondition(lstat(largeCtrlURL.path, &afterCtrl) == 0)
        precondition(afterCtrl.st_mtimespec.tv_sec == beforeCtrl.st_mtimespec.tv_sec &&
                     afterCtrl.st_mtimespec.tv_nsec == beforeCtrl.st_mtimespec.tv_nsec &&
                     afterCtrl.st_blocks == beforeCtrl.st_blocks)
        precondition(!DeckMacJIT.complete(largeCtrlURL, size: Int64(largeSize)))

        // Ordinary non-flock handle writes 64 KiB and 192 KiB at tail before and during verify.
        for tailBytes in [65_536, 196_608] {
            let tailOffset = largeSize - UInt64(tailBytes)
            let payload = patternData(byteCount: tailBytes, seed: UInt8(tailBytes == 65_536 ? 0x21 : 0x63))

            // Case A: write before verify.
            let nameBefore = "large-60m-before-\(tailBytes).pak"
            let urlBefore = makeFile(nameBefore, size: largeSize, writes: [(0, head1MiB)], holes: [largeHole])
            let entryBefore = DepotManifest.FileEntry(filename: nameBefore, size: largeSize, flags: 0, chunks: largeChunks)
            let sparseBefore = DeckMacJIT.SparseFile(path: nameBefore, size: largeSize, holes: [largeHole])
            let manifestBefore = makeManifest(depot: 100, gid: 1001, files: [entryBefore])
            ordinaryWrite(urlBefore, payload, tailOffset)
            precondition(readSlice(urlBefore, offset: tailOffset, count: tailBytes) == payload)
            let beforeOK = try DeckMacSparse.verify([sparseBefore], expectedDepots: [100: 1001],
                                                    manifests: [manifestBefore], in: dir)
            precondition(!beforeOK)
            precondition(readSlice(urlBefore, offset: tailOffset, count: tailBytes) == payload,
                         "tail \(tailBytes) bytes overwritten after pre-verify ordinary write")
            precondition(readSlice(urlBefore, offset: 0, count: head1MiB.count) == head1MiB)

            // Case B: concurrent non-flock ordinary write while read-only verify runs.
            let nameDuring = "large-60m-during-\(tailBytes).pak"
            let urlDuring = makeFile(nameDuring, size: largeSize, writes: [(0, head1MiB)], holes: [largeHole])
            let entryDuring = DepotManifest.FileEntry(filename: nameDuring, size: largeSize, flags: 0, chunks: largeChunks)
            let sparseDuring = DeckMacJIT.SparseFile(path: nameDuring, size: largeSize, holes: [largeHole])
            let manifestDuring = makeManifest(depot: 100, gid: 1001, files: [entryDuring])
            let writerDone = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                ordinaryWrite(urlDuring, payload, tailOffset)
                writerDone.signal()
            }
            _ = try DeckMacSparse.verify([sparseDuring], expectedDepots: [100: 1001],
                                         manifests: [manifestDuring], in: dir)
            writerDone.wait()
            precondition(readSlice(urlDuring, offset: tailOffset, count: tailBytes) == payload,
                         "tail \(tailBytes) bytes overwritten during concurrent verify")
            precondition(readSlice(urlDuring, offset: 0, count: head1MiB.count) == head1MiB)
        }

        // ---- 5. Bilingual verification messages, switching, and persistence ----
        let pairs: [(DeckLanguage) -> String] = [
            DeckMacSparse.Message.verifying,
            DeckMacSparse.Message.retrying,
            DeckMacSparse.Message.connection,
            DeckMacSparse.Message.rateLimit,
            DeckMacSparse.Message.mismatch,
        ]
        for message in pairs {
            let zh = message(.chinese)
            let en = message(.english)
            precondition(!zh.isEmpty && !en.isEmpty && zh != en)
            precondition(en.range(of: "[一-鿿]", options: .regularExpression) == nil,
                         "English sparse message still contains CJK: \(en)")
        }
        precondition(DeckMacSparse.Message.verifying(in: .english) == "Verifying game resources…")
        precondition(DeckMacSparse.Message.retrying(in: .english) == "Steam disconnected. Retrying…")
        precondition(DeckMacSparse.Message.connection(in: .english) ==
                     "Steam timed out or disconnected. Reconnect and tap Play to verify sparse files.")
        precondition(DeckMacSparse.Message.rateLimit(in: .english) ==
                     "Steam is limiting requests. Wait a moment, then tap Play again.")
        precondition(DeckMacSparse.Message.mismatch(in: .english) ==
                     "The Mac executable, libraries or resources don’t match a supported build. Verify files in Game Options.")

        // Simulate switching language live and reopening persisted UserDefaults.
        let suite = "DeckMacSparseLang-\(UUID().uuidString)"
        let persisted = UserDefaults(suiteName: suite)!
        defer { persisted.removePersistentDomain(forName: suite) }
        let defaults = UserDefaults.standard
        let savedArgs = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(savedArgs, forName: UserDefaults.argumentDomain)
            DeckLanguage.refresh()
        }
        for choice in [DeckLanguage.Preference.english, .chinese, .english] {
            choice.save(to: persisted)
            let reopened = UserDefaults(suiteName: suite)!
            // Read the persisted domain directly so the CLI -GLaDiOS.interfaceLanguage flag does not mask it.
            let stored = reopened.persistentDomain(forName: suite)?[DeckLanguage.Preference.key] as? String
            let loaded = DeckLanguage.Preference(stored: stored)
            precondition(loaded == choice)
            var values = savedArgs
            values[DeckLanguage.Preference.key] = loaded.rawValue
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(values, forName: UserDefaults.argumentDomain)
            DeckLanguage.refresh()
            let expected = choice == .chinese ? DeckLanguage.chinese : .english
            precondition(DeckLanguage.current == expected)
            for message in pairs {
                precondition(message(.current) == message(expected))
            }
        }
        DeckLanguage.Preference.system.save(to: persisted)
        precondition(persisted.persistentDomain(forName: suite)?[DeckLanguage.Preference.key] == nil)

        print("Steam sparse: checkFile hole rejection, partial overlaps, unsorted chunks, read-only manifest verification, 60 MiB non-flock write safety, bilingual copy and negative cases passed")
    }
}
