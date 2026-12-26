// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

extension SteamMacCheck {
    static func testProbe(in folder: URL) async throws {
        typealias Kind = DeckMacBundle.Architecture
        let bundle = "Test.app", plist = "Test.app/Contents/Info.plist"
        let binary = "Test.app/Contents/MacOS/Test"
        var parts = [Data: Data]()
        var requests = [Data]()
        let original = try Data(contentsOf: folder.appendingPathComponent(binary))
        let x64 = try Data(contentsOf: folder.appendingPathComponent("intel"))
        func file(_ name: String, _ data: Data, flags: UInt32 = 0x20) -> DepotManifest.FileEntry {
            var chunks = [DepotManifest.ChunkEntry]()
            for i in stride(from: 0, to: data.count, by: 4096) {
                let block = data.subdata(in: i..<min(i + 4096,data.count))
                let sha = Data(Insecure.SHA1.hash(data: block))
                parts[sha] = block
                chunks.append(.init(sha: sha, crc: 0, offset: UInt64(i), compressedSize: 123,
                                    uncompressedSize: UInt32(block.count)))
            }
            return .init(filename: name, size: UInt64(data.count), flags: flags, chunks: chunks.reversed())
        }
        func probe(_ entry: DeckMacGame.Entry, _ list: [DepotManifest.FileEntry],
                   _ kind: Kind?, corrupt: Bool = false) async throws {
            var manifest = DepotManifest(depotID: 1, manifestGID: 4, creationTime: 0, totalUncompressedSize: 0,
                                         totalCompressedSize: 0)
            manifest.files = list
            requests = []
            do {
                let result = try await DeckMacProbe.inspect(entry, manifests: [manifest]) { id, chunk in
                    precondition(id == 1 && !requests.contains(chunk.sha))
                    requests.append(chunk.sha)
                    guard let block = parts[chunk.sha] else { preconditionFailure("unplanned request") }
                    return corrupt ? Data(repeating: 0, count: block.count) : block
                }
                precondition(result == kind, "unexpected platform result")
            } catch DeckMacProbe.Failure.unknown {
                precondition(kind == nil, "valid program was not recognized")
            }
        }
        let info = file(plist, try Data(contentsOf: folder.appendingPathComponent(plist)), flags: 0)
        let universal = file(binary, original)
        try await probe(.application("test.app"), [info, universal], .apple)
        precondition(requests.count < universal.chunks.count)
        try await probe(.application(bundle), [info, file(binary,x64)], .intel64)
        try await probe(.application(bundle), [info, universal], nil, corrupt: true)
        try await probe(.application(bundle), [info, universal, file(binary.uppercased(),original)], nil)
        try await probe(.application(bundle), [info], nil)
        try await probe(.application(bundle), [file(plist,Data("bad".utf8)), universal], nil)
        let flat = DeckMacGame.Entry.standalone("game")
        try await probe(flat, [file("Game", x64)], .intel64)
        try await probe(flat, [file("game", original)], .apple)
        try await probe(flat, [file("game", Data("#!/bin/sh\n".utf8))], .script)
        try await probe(flat, [file("game", Data([0xca,0xfe,0xba,0xbe,0xff,0xff,0xff,0xff]))], nil)
        try await probe(flat, [file("game", try Data(contentsOf: folder.appendingPathComponent("mobile")))], nil)
        try await probe(flat, [file("game", x64, flags: 0x200)], nil)
        precondition(requests.isEmpty)
        try await probe(flat, [file("game", x64, flags: DepotManifest.customExecutableFlag)], nil)
        precondition(requests.isEmpty)
        try await probe(.standalone("../game"), [file("../game",x64)], nil)
        precondition(requests.isEmpty)
        // A compact 32-bit Intel executable header with the old macOS
        // minimum-version command. No legacy toolchain or Rosetta needed.
        func words(_ values: [UInt32], big: Bool = false) -> Data {
            var result = Data()
            for value in values {
                var encoded = big ? value.bigEndian : value.littleEndian
                withUnsafeBytes(of: &encoded) { result.append(contentsOf: $0) }
            }
            return result
        }
        let legacy = words([0xfeedface, 7, 3, 2, 1, 16, 0, 0x24, 16, 0x000a0600, 0x000a0600])
        try await probe(flat, [file("game",legacy)], .intel32)
        // A FAT64 table uses a 64-bit offset and size for each slice.
        var table = words([0xcafebabf, 1, 7, 3, 0, 4096, 0, UInt32(legacy.count), 12, 0], big: true)
        table.append(Data(repeating: 0, count: 4096-table.count))
        table.append(legacy)
        try await probe(flat, [file("game",table)], .intel32)
        table.replaceSubrange(8..<12, with:words([0x0100000c],big:true))
        try await probe(flat, [file("game",table)], nil)
        table.replaceSubrange(16..<24, with:words([.max,.max],big:true))
        try await probe(flat, [file("game",table)], nil)
        // A header from a different platform or a dynamic library cannot
        // produce an Intel-only result just because the CPU field matches.
        var mobile = legacy
        mobile.replaceSubrange(28..<32,with:words([0x25]))
        try await probe(flat, [file("game",mobile)], nil)
        var library = legacy
        library.replaceSubrange(12..<16,with:words([6]))
        try await probe(flat, [file("game",library)], nil)
        var truncated = original
        truncated.removeLast(100)
        try await probe(flat, [file("game",truncated)], nil)
        var overlap = original
        overlap.replaceSubrange(36..<40,with:original[16..<20])
        try await probe(flat, [file("game",overlap)], nil)
        let invalid = DepotManifest.FileEntry(filename: "game", size: 7 << 20, flags: 0,
            chunks: [.init(sha: Data(repeating: 0, count: 20), crc: 0, offset: 0, compressedSize: 1,
                           uncompressedSize: 7 << 20)])
        try await probe(flat, [invalid], nil)
        precondition(requests.isEmpty)
        // Missing and ambiguous plists never reach the chunk reader. Cancel
        // inside the lookup task so the test cannot race the file scan.
        for files in [[universal], [info, info]] {
            let manifest = DepotManifest(depotID: 1, manifestGID: 4, creationTime: 0,
                                         totalUncompressedSize: 0, totalCompressedSize: 0, files: files)
            for cancel in [false, true] {
                let lookup = Task {
                    if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                    return try await DeckMacProbe.inspect(.application(bundle), manifests: [manifest]) { _, _ in
                        preconditionFailure("missing or ambiguous plist must not issue a request")
                    }
                }
                do {
                    _ = try await lookup.value
                    preconditionFailure("missing or ambiguous plist")
                } catch is CancellationError where cancel {
                } catch DeckMacProbe.Failure.unknown where !cancel {}
            }
        }
        var context = DepotManifest(depotID: 2, manifestGID: 3, creationTime: 0,
                                    totalUncompressedSize: 0, totalCompressedSize: 0)
        context.files = [file("game",x64)]
        do {
            _ = try await DeckMacProbe.inspect(flat, manifests: [context]) { _,_ in throw CancellationError() }
            preconditionFailure("cancellation must not yield a platform")
        } catch is CancellationError {}
        do {
            _ = try await DeckMacProbe.inspect(flat, manifests: [context, context]) { _,_ in
                preconditionFailure("duplicate manifest must not issue a request")
            }
            preconditionFailure("duplicate manifest")
        } catch DeckMacProbe.Failure.unknown {}
        print("Steam Mac: bounded pre-download check, universal slices, Intel, scripts, malformed and altered chunks passed")
    }
}
