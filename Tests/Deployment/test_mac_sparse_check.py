# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the injected DepotDownloader.checkFile sparse-hole check on real APFS files."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

HARNESS = """
import CommonCrypto
import CryptoKit
import Darwin
import Foundation

struct DepotManifest {
    struct ChunkEntry {
        var sha: Data
        var offset: UInt64
        var uncompressedSize: UInt32
    }
}

@main enum SparseCheckTest {
    static func checkFile(_ path: String, chunks: [DepotManifest.ChunkEntry]) throws -> [Bool] {
        var results = [Bool](repeating: false, count: chunks.count)
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return results }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        _ = fcntl(fd, F_RDAHEAD, 1)
        let blockSize = 16 << 20
        var block: [UInt8] = []
        var blockStart: UInt64 = 0, blockLength = 0
        // SPARSE_CHECK_BLOCK
            // Refill when this chunk is not wholly inside the block.
            if chunk.offset < blockStart || chunk.offset + UInt64(length) > blockStart + UInt64(blockLength) {
                blockStart = chunk.offset
                if block.isEmpty { block = [UInt8](repeating: 0, count: blockSize) }
                blockLength = block.withUnsafeMutableBytes { max(0, pread(fd, $0.baseAddress, blockSize, off_t(chunk.offset))) }
                if blockLength < length { continue }
            }
            let start = Int(chunk.offset - blockStart)
            block.withUnsafeBytes { raw in _ = CC_SHA1(raw.baseAddress! + start, CC_LONG(length), &digest) }
            results[i] = Data(digest) == chunk.sha
        }
        return results
    }

    static func chunk(_ data: Data, at offset: UInt64) -> DepotManifest.ChunkEntry {
        .init(sha: Data(Insecure.SHA1.hash(data: data)), offset: offset, uncompressedSize: UInt32(data.count))
    }

    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let block = 16_384
        let size = off_t(block * 6)
        let url = dir.appendingPathComponent("test.pak")
        let fd = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        precondition(fd >= 0)
        precondition(ftruncate(fd, size) == 0)

        let d0 = Data(repeating: 0xAA, count: block)
        let d1 = Data(repeating: 0xBB, count: 4096)
        let z1 = Data(count: block * 2 - 4096) // partial lead allocated + block 2 hole
        let z3 = Data(count: block)            // wholly in hole block 3
        let d4 = Data(repeating: 0xCC, count: block)
        let z5 = Data(count: block)            // trailing hole block 5

        var blk1 = Data(count: block)
        blk1.replaceSubrange(0..<4096, with: d1)
        d0.withUnsafeBytes { _ = pwrite(fd, $0.baseAddress!, block, 0) }
        blk1.withUnsafeBytes { _ = pwrite(fd, $0.baseAddress!, block, off_t(block)) }
        d4.withUnsafeBytes { _ = pwrite(fd, $0.baseAddress!, block, off_t(block * 4)) }
        for (offset, len) in [(block * 2, block), (block * 3, block), (block * 5, block)] {
            var spec = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(offset), fp_length: off_t(len))
            precondition(fcntl(fd, F_PUNCHHOLE, &spec) == 0)
        }
        close(fd)

        let chunks: [DepotManifest.ChunkEntry] = [
            chunk(d0, at: 0),
            chunk(d1, at: UInt64(block)),
            chunk(z1, at: UInt64(block + 4096)),
            chunk(z3, at: UInt64(block * 3)),
            chunk(d4, at: UInt64(block * 4)),
            chunk(z5, at: UInt64(block * 5)),
        ]
        let actual = try checkFile(url.path, chunks: chunks)
        guard actual == [true, true, false, false, true, false] else {
            print("Unexpected sparse checkFile results:", actual)
            exit(1)
        }
        let reversed = try checkFile(url.path, chunks: chunks.reversed())
        guard reversed == actual.reversed() else {
            print("Unexpected unsorted checkFile results:", reversed)
            exit(1)
        }
        let wfd = open(url.path, O_RDWR)
        precondition(wfd >= 0)
        z1.withUnsafeBytes { _ = pwrite(wfd, $0.baseAddress!, z1.count, off_t(block + 4096)) }
        z3.withUnsafeBytes { _ = pwrite(wfd, $0.baseAddress!, z3.count, off_t(block * 3)) }
        z5.withUnsafeBytes { _ = pwrite(wfd, $0.baseAddress!, z5.count, off_t(block * 5)) }
        close(wfd)
        let after = try checkFile(url.path, chunks: chunks)
        guard after.allSatisfy({ $0 }) else {
            print("Unexpected checkFile results after materialization:", after)
            exit(1)
        }
    }
}
"""


@unittest.skipUnless(sys.platform == "darwin", "requires Darwin SEEK_HOLE and Swift")
class MacSparseCheckTests(unittest.TestCase):
    def test_injected_check_file_rejects_all_hole_overlaps(self):
        source = (ROOT / "Tools/Build/mac_games.py").read_text()
        anchor = "        #if canImport(Darwin)\n        // ftruncate creates sparse holes."
        start = source.index(anchor)
        end = source.index("            #endif''')", start) + len("            #endif")
        block = source[start:end]
        with tempfile.TemporaryDirectory() as folder:
            swift = Path(folder) / "SparseCheck.swift"
            swift.write_text(HARNESS.replace("        // SPARSE_CHECK_BLOCK", block))
            exe = Path(folder) / "sparse-check"
            subprocess.run(["xcrun", "swiftc", "-O", "-j", "1", "-num-threads", "1",
                            "-whole-module-optimization", "-swift-version", "6", "-parse-as-library",
                            swift, "-o", exe], check=True)
            subprocess.run([exe], check=True, timeout=10)
