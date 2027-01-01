// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// An explicit Display setting for the Steam retail game. Only the generated
/// WindowsNoEditor configuration is eligible. Never create it before first run.
struct DeckStellarBladeLighting {
    static let path = "wine/drive_c/users/mobile/AppData/Local/SB/Saved/Config/WindowsNoEditor/Engine.ini"
    static let backup = "StellarBlade-Engine-v1.original"
    enum State { case off, on, missing, busy, custom }

    let documents: URL
    let support: URL
    private var file: URL { documents.appendingPathComponent(Self.path) }
    private var copy: URL { support.appendingPathComponent(Self.backup) }
    private var marker: URL { support.appendingPathComponent("bcd-session-open.json") }

    private struct Snapshot {
        let original: Data
        let fixed: Data
        let current: Data
        let saved: Bool
        var enabled: Bool { current == fixed }
    }

    // Match the two settings tested on the opening beach. Preserve every
    // original byte, including a possible BOM and the game's newline style.
    static func corrected(_ original: Data) -> Data? {
        guard original.count < 65_536, !original.contains(0),
              let text = String(data: original, encoding: .utf8) else { return nil }
        let compact = text.lowercased().filter { !$0.isWhitespace }
        guard compact.contains("[core.system]"), !compact.contains("[systemsettings]"),
              !compact.contains("r.distancefieldao"), !compact.contains("r.translucentlightingvolume")
        else { return nil }
        let eol = text.contains("\r\n") ? "\r\n" : "\n"
        let section = ["[SystemSettings]", "r.DistanceFieldAO=0", "r.TranslucentLightingVolume=0", "", ""]
        let prefix = text.hasSuffix(eol) ? "" : eol
        let result = original + Data((prefix + section.joined(separator: eol)).utf8)
        return result.count < 65_536 ? result : nil
    }

    private func absent(_ url: URL) -> Bool {
        do { _ = try FileManager.default.attributesOfItem(atPath: url.path); return false }
        catch { return (error as? CocoaError)?.code == .fileReadNoSuchFile }
    }

    private func directory(_ url: URL) -> Bool {
        let info = try? FileManager.default.attributesOfItem(atPath: url.path)
        return info?[.type] as? FileAttributeType == .typeDirectory
    }

    private func read(_ url: URL) -> Data? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              (info[.referenceCount] as? NSNumber)?.intValue == 1,
              let count = (info[.size] as? NSNumber)?.intValue, (1..<65_536).contains(count),
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 65_536), bytes.count == count else { return nil }
        return bytes
    }

    private func inspect() -> (State, Snapshot?) {
        guard directory(support), directory(documents) else { return (.missing, nil) }
        guard absent(marker) else { return (.busy, nil) }
        var parent = documents
        for part in Self.path.split(separator: "/").dropLast() {
            parent.appendPathComponent(String(part))
            guard directory(parent) else { return (.missing, nil) }
        }
        guard !absent(file) else { return (.missing, nil) }
        guard let live = read(file) else { return (.custom, nil) }
        let saved = !absent(copy)
        guard let original = saved ? read(copy) : live,
              let fixed = Self.corrected(original), live == original || live == fixed
        else { return (.custom, nil) }
        let snapshot = Snapshot(original: original, fixed: fixed, current: live, saved: saved)
        return (snapshot.enabled ? .on : .off, snapshot)
    }

    var state: State { inspect().0 }

    /// Run only for an explicit toggle on the serial game settings path.
    /// Recheck after backing up so a stale page cannot undo another editor.
    func setEnabled(_ enabled: Bool) -> Bool {
        guard let snapshot = inspect().1 else { return false }
        if snapshot.enabled == enabled { return true }
        do {
            if !snapshot.saved {
                try snapshot.original.write(to: copy, options: .withoutOverwriting)
            }
            guard let next = inspect().1, next.saved, next.original == snapshot.original,
                  next.current == snapshot.current, absent(marker) else { return false }
            try (enabled ? next.fixed : next.original).write(to: file, options: .atomic)
            return state == (enabled ? .on : .off)
        } catch { return false }
    }
}
