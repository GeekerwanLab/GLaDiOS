#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Replay storage rebuilds with synthetic capacity readings and an unchanged device."""
from pathlib import Path
import subprocess
import sys
import tempfile

live = (Path(sys.argv[1]) / "app/Madeira/BCDLiveStore.swift").read_text()
start = live.index("    private func refreshStorage() {")
end = live.index("    private static func deviceSpace()", start)
fixture = """
import Foundation
struct Values {
    let volumeAvailableCapacityForImportantUsage: Int64?
    var volumeAvailableCapacity: Int?
}
struct URL: Equatable {
    let path: String
    let free: Int64?
    static func == (a: URL, b: URL) -> Bool { a.path == b.path }
    func resourceValues(forKeys: Set<URLResourceKey>) throws -> Values {
        precondition(!Thread.isMainThread)
        guard let free else { throw CocoaError(.fileReadNoPermission) }
        return Values(volumeAvailableCapacityForImportantUsage: free)
    }
}
@MainActor final class ExternalDrives {
    static let shared = ExternalDrives()
    let folders = [(name: "USB", id: UUID())]
    var mounted = [UUID: URL]()
    struct Mount { let root: URL }
    nonisolated static func externalRoot(for path: String) throws -> Mount? {
        Mount(root: URL(path: path, free: nil))
    }
}
@MainActor final class SteamOwnedLibrary { static let shared = SteamOwnedLibrary(); var downloads = [1: 0] }
@MainActor final class SteamGamesModel { static let shared = SteamGamesModel(); var games = [Int]() }
@MainActor final class LibraryModel { static let shared = LibraryModel(); var entries = [Int]() }
struct System { var freeDeviceBytes: Int64?, totalDeviceBytes: Int64?, freeExternalBytes: Int64? }
struct Store { var system = System() }
@main @MainActor final class Live {
    private var store = Store()
    private static func deviceSpace() -> (free: Int64?, total: Int64?) { (90, 120) }
""" + live[start:end] + """
    private func expect(_ bytes: Int64?) async throws {
        for _ in 0..<200 where measuringExternal != nil { try await Task.sleep(for: .milliseconds(5)) }
        guard measuringExternal == nil, store.system.freeExternalBytes == bytes else {
            print("Expected", bytes as Any, "got", store.system.freeExternalBytes as Any)
            exit(1)
        }
    }
    static func main() async throws {
        let live = Live(), drives = ExternalDrives.shared, steam = SteamOwnedLibrary.shared
        func mount(_ free: Int64?) { drives.mounted[drives.folders[0].id] = URL(path: "A", free: free) }
        live.refreshStorage()
        mount(30)
        live.store.system.freeExternalBytes = live.externalSpace(("USB", "A"))
        try await live.expect(30)
        mount(4)
        steam.downloads[1] = 50
        live.storageAsked = .distantPast
        live.refreshStorage()
        precondition(live.measuringExternal == nil)
        try await live.expect(30)
        steam.downloads.removeAll()
        live.refreshStorage()
        try await live.expect(4)

        // Complete another installation before the main actor can receive the first answer.
        mount(3)
        SteamGamesModel.shared.games = [1]
        live.refreshStorage()
        let pending = live.measuringExternal
        mount(1)
        SteamGamesModel.shared.games.append(2)
        live.refreshStorage()
        precondition(pending != nil && pending == live.measuringExternal && live.store.system.freeExternalBytes == nil)
        try await live.expect(1)
        mount(30)
        SteamGamesModel.shared.games.removeAll()
        live.refreshStorage()
        try await live.expect(30)
        mount(nil)
        LibraryModel.shared.entries = [1]
        live.refreshStorage()
        try await live.expect(nil)
        mount(20)
        LibraryModel.shared.entries.removeAll()
        live.refreshStorage()
        try await live.expect(20)
        drives.mounted.removeAll()
        live.store.system.freeExternalBytes = live.externalSpace(nil)
        steam.downloads[2] = 0
        live.refreshStorage()
        precondition(live.measuringExternal == nil && live.store.system.freeExternalBytes == nil)
        print("External install space refresh passed")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    source = Path(directory) / "Probe.swift"
    source.write_text(fixture)
    binary = Path(directory) / "probe"
    subprocess.run(["xcrun", "swiftc", "-j1", "-swift-version", "6", "-parse-as-library",
                    source, "-o", binary], check=True)
    subprocess.run([binary], check=True)
