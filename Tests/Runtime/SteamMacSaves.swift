// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension SteamMacCheck {
    static func testMacSaves() throws {
        let response = Data([8, 1, 16, 4, 24, 2, 32, 12])
        let limit = try DeckMacSaveLimit.read(response)
        precondition(limit?.used == 4 && limit?.existing == 1 && limit?.bytes == 12 && limit?.files == 2)
        precondition(DeckMacSaveLimit.request(42) == Data([8, 42]))
        for invalid in [Data(), Data(response.dropLast()), response + response, Data([24, 1, 32, 0]),
                        Data([24, 0, 32, 1]), Data([24, 1, 34, 1, 1]), Data(repeating: 0, count: 1025)] {
            precondition((try? DeckMacSaveLimit.read(invalid)) == nil)
        }
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let steam = root.appendingPathComponent("wine/drive_c/Program Files (x86)/Steam")
        let target = root.appendingPathComponent("GLaDiOS/MacSaves/1868140")
        let support = root.appendingPathComponent("Application Support")
        try manager.createDirectory(at: support, withIntermediateDirectories: true)
        let native = support.appendingPathComponent("com.nexon.dave/SteamSData")
        func remote(_ id: UInt64) -> URL { steam.appendingPathComponent("userdata/\(id)/1868140/remote") }
        func open(_ id: UInt64, app: UInt32 = 1868140, quota: DeckMacSaveLimit? = nil) throws -> DeckMacSaves {
            try DeckMacSaves.openStore(documents: root, support: support, steam: steam, user: id, app: app, limit: quota)
        }
        let slot = "GameSave_00_GD.sav", photo = "GameSave_00_PZ.sav", options = "GameSave_00_UO.sav"
        let original = Data([1, 2, 3, 4]), changed = Data([9, 8, 7, 6, 5])
        let source = remote(1).appendingPathComponent(slot)
        try manager.createDirectory(at: remote(1), withIntermediateDirectories: true)
        try original.write(to: source)
        let savedAt = Date(timeIntervalSince1970: 1_600_000_000)
        try manager.setAttributes([.modificationDate: savedAt], ofItemAtPath: source.path)
        try changed.write(to: remote(1).appendingPathComponent("private.dat"))
        precondition((try? open(1, app: 3117820)) == nil && (try? open(0)) == nil)
        let store = try open(1, quota: limit)
        let actual = native.appendingPathComponent("1/" + slot)
        precondition((try? Data(contentsOf: actual)) == original)
        let originalDate = try manager.attributesOfItem(atPath: actual.path)[.modificationDate] as? Date
        precondition(originalDate == savedAt)
        precondition((try? manager.contentsOfDirectory(atPath: native.appendingPathComponent("1").path)) == [slot])
        // The runtime library uses these exact Objective-C selectors.
        for selector in ["quota", "count", "name:", "size:", "timestamp:", "load:", "store:data:", "remove:",
                         "submit:data:", "completedWrite", "writeResult:consume:", "flush"] {
            precondition(store.responds(to: NSSelectorFromString(selector)))
        }
        precondition(store.count == 1 && store.name(0) == slot && store.name(-1) == nil && store.name(1) == nil)
        precondition(store.size(slot) == 4 && store.timestamp(slot) == 1_600_000_000 && store.load(slot.uppercased()) == original)
        precondition(store.quota == [12, 8])
        for invalid in ["", "../" + slot, "a/" + slot, "GameSave_✓.sav", "private.dat", "GameSave_\\x.sav",
                        "GameSave_../bad.sav", "GameSave_x\0.sav", "GameSave_" + String(repeating: "x", count: 150) + ".sav"] {
            precondition(store.load(invalid) == nil && store.size(invalid) == -1 && !store.remove(invalid))
            precondition(!store.store(invalid, data: original))
        }
        precondition(!store.store(photo, data: Data()) && !store.store(photo, data: changed + changed))
        precondition(store.store(photo, data: changed) && store.quota == [12, 3])
        precondition(!store.store(options, data: Data([0])) && !store.store(slot, data: changed + changed))
        precondition(store.store(slot.lowercased(), data: changed) && store.load(slot) == changed)
        precondition(store.store(slot, data: Data([0])) && store.remove(slot) && !store.remove(slot))
        let backup = target.appendingPathComponent("1/Previous/" + slot)
        precondition((try? Data(contentsOf: backup)) == original && (try? Data(contentsOf: source)) == original)
        let backedUpAt = try manager.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date
        precondition(backedUpAt == savedAt)
        let reopened = try open(1)
        precondition(reopened.count == 1 && reopened.load(slot) == nil && reopened.load(photo) == changed)
        precondition(reopened.quota?.last?.uint64Value ?? 0 > 0)
        let other = try open(2)
        precondition(other.count == 0 && other.store(slot, data: changed) && reopened.load(slot) == nil)
        for id: UInt64 in [3, 4] {
            try manager.createDirectory(at: remote(id), withIntermediateDirectories: true)
            let bad = remote(id).appendingPathComponent(slot)
            if id == 3 { try manager.createSymbolicLink(at: bad, withDestinationURL: source) }
            else { try manager.linkItem(at: source, to: bad) }
            precondition((try? open(id)) == nil)
            precondition(!manager.fileExists(atPath: target.appendingPathComponent(String(id)).path))
            try manager.removeItem(at: bad)
        }
        let active = target.appendingPathComponent("1/" + photo)
        try manager.removeItem(at: active)
        try manager.createSymbolicLink(at: active, withDestinationURL: source)
        precondition(reopened.load(photo) == nil && !reopened.store(photo, data: changed) && !reopened.remove(photo))
        precondition((try? open(1)) == nil && (try? Data(contentsOf: source)) == original)
        let entries = try manager.contentsOfDirectory(atPath: target.path)
        precondition(entries.sorted() == ["1", "2"])
        // A game may read SteamSData before touching RemoteStorage. Do not
        // replace either local copy with an older Steam file on relaunch.
        let local = native.appendingPathComponent("11/" + slot)
        try manager.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try changed.write(to: local)
        try manager.createDirectory(at: remote(11), withIntermediateDirectories: true)
        let stale = remote(11).appendingPathComponent(slot)
        try original.write(to: stale)
        let existing = try open(11)
        precondition(existing.load(slot) == changed && (try? Data(contentsOf: local)) == changed)
        precondition(existing.store(slot, data: original))
        precondition((try? open(11))?.load(slot) == original && (try? Data(contentsOf: local)) == changed)
        precondition((try? Data(contentsOf: stale)) == original)
        // Recover a copy of Documents on a fresh device, or retry an
        // interrupted import where only the first folder was committed.
        let restored = target.appendingPathComponent("12/" + slot)
        try manager.createDirectory(at: restored.deletingLastPathComponent(), withIntermediateDirectories: true)
        try changed.write(to: restored)
        let fresh = try open(12)
        precondition(fresh.load(slot) == changed)
        precondition((try? Data(contentsOf: native.appendingPathComponent("12/" + slot))) == changed)
        for n in ["13", "14", "15"] {
            let path = native.appendingPathComponent(n)
            if n == "13" { try manager.createSymbolicLink(at: path, withDestinationURL: remote(1)) }
            else {
                try manager.createDirectory(at: path, withIntermediateDirectories: true)
                let item = path.appendingPathComponent(slot)
                if n == "14" { try manager.createSymbolicLink(at: item, withDestinationURL: source) }
                else { try manager.linkItem(at: source, to: item) }
            }
            precondition((try? open(UInt64(n)!)) == nil)
            precondition(!manager.fileExists(atPath: target.appendingPathComponent(n).path))
            try manager.removeItem(at: path)
        }
        precondition((try? Data(contentsOf: source)) == original)
        print("PASS: DAVE native save import, restore, per-account separation and existing progress")
        try manager.createSymbolicLink(at: target.appendingPathComponent("3"), withDestinationURL: remote(1))
        precondition((try? open(3)) == nil)
        let link = target.appendingPathComponent("2/Previous")
        try manager.createSymbolicLink(at: link, withDestinationURL: remote(1))
        precondition(!other.store(slot, data: original) && !other.remove(slot) && other.load(slot) == changed)
        precondition((try? Data(contentsOf: source)) == original)
        let asyncStore = try open(6, quota: limit)
        precondition(asyncStore.submit("../" + slot, data: changed) == 0 && asyncStore.submit(slot, data: Data()) == 0)
        let first = asyncStore.submit(slot, data: original)
        let second = asyncStore.submit(slot, data: changed)
        let tooLarge = asyncStore.submit(photo, data: changed + changed)
        precondition(first > 0 && first < second && second < tooLarge)
        asyncStore.flush()
        precondition(asyncStore.completedWrite() == first && asyncStore.completedWrite() == second)
        precondition(asyncStore.completedWrite() == tooLarge && asyncStore.completedWrite() == 0)
        precondition(asyncStore.writeResult(first, consume: false) == 1 && asyncStore.writeResult(first, consume: true) == 1)
        precondition(asyncStore.writeResult(first, consume: true) == -1 && asyncStore.writeResult(second, consume: true) == 1)
        precondition(asyncStore.writeResult(tooLarge, consume: true) == 2 && asyncStore.load(photo) == nil)
        precondition(asyncStore.load(slot) == changed)
        let copy = target.appendingPathComponent("6/Previous/" + slot)
        precondition((try? Data(contentsOf: copy)) == original)
        for _ in 0..<128 { precondition(asyncStore.submit(slot, data: changed) != 0) }
        asyncStore.flush()
        precondition(asyncStore.submit(slot, data: changed) == 0)
        let ignored = asyncStore.completedWrite()
        let next = asyncStore.submit(slot, data: original)
        precondition(ignored != 0 && next != 0 && asyncStore.writeResult(ignored, consume: true) == -1)
        precondition(asyncStore.load(slot) == original && asyncStore.writeResult(next, consume: true) == 1)
        for _ in 0..<127 { precondition(asyncStore.completedWrite() != 0) }
        precondition(asyncStore.completedWrite() == 0)
        print("PASS: account-scoped local saves, import, quota, atomic updates, backups and link rejection")
    }
}
