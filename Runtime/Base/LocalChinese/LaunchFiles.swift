// SPDX-License-Identifier: GPL-3.0-only
// Local changes, 2026-12-17. Bounded reads, all performed away from the UI thread.
import Foundation

struct LaunchFiles {
    let support: URL
    let documents: URL
    let boot: Double
    private var marker: URL { support.appendingPathComponent("bcd-session-open.json") }
    private var wine: URL { documents.appendingPathComponent("wine") }
    private var ledger: URL { wine.appendingPathComponent("bcd-dock-installs.json") }
    private var cmd: URL { wine.appendingPathComponent("drive_c/bcd-dock-installers.cmd") }
    private var result: URL { wine.appendingPathComponent("drive_c/bcd-dock-installers.result") }
    private var log: URL { documents.appendingPathComponent("bcd-log.txt") }

    private func attrs(_ url: URL) -> [FileAttributeKey: Any]? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              a[.type] as? FileAttributeType == .typeRegular else { return nil }
        return a
    }
    private func read(_ url: URL, max: Int, prefix: Bool = false) -> Data? {
        guard let a = attrs(url), let n = a[.size] as? NSNumber,
              n.intValue > 0, prefix || n.intValue <= max,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: max), prefix || data.count == n.intValue else { return nil }
        return data
    }
    private func absent(_ url: URL) -> Bool {
        do { _ = try FileManager.default.attributesOfItem(atPath: url.path); return false }
        catch let e as NSError { return e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError }
    }
    func active() -> Double? {
        guard let data = read(marker, max: 8192),
              let m = try? JSONDecoder().decode(LaunchCore.Marker.self, from: data),
              let ino = attrs(log)?[.systemFileNumber] as? NSNumber,
              m.current(logNumber: ino.uint64Value, boot: boot, now: Date().timeIntervalSince1970)
              else { return nil }
        return m.startedAt
    }
    struct Finding {
        let at: Double
        let id: Int
        let decision: LaunchCore.Notice
        let original: Data
    }
    func inspect(_ at: Double, seconds: Int) -> Finding? {
        guard active() == at, let data = read(ledger, max: 1 << 20),
              let plan = try? JSONDecoder().decode(LaunchCore.Plan.self, from: data), plan.active,
              let modified = attrs(cmd)?[.modificationDate] as? Date,
              modified.timeIntervalSince1970 >= boot - 1, abs(at - modified.timeIntervalSince1970) < 90,
              let batch = read(cmd, max: 128 << 10), let script = String(data: batch, encoding: .utf8)
              else { return nil }
        var progress: String?
        if !absent(result) {
            guard let bytes = read(result, max: 16384), let text = String(data: bytes, encoding: .utf8),
                  seconds >= 90, !text.contains("start "), !text.contains("exit "), !text.contains("end") else { return nil }
            progress = text
        }
        guard let bytes = read(log, max: 2 << 20, prefix: true),
              let diagnosis = LaunchCore.check(plan: plan, script: script, result: progress,
                  log: String(decoding: bytes, as: UTF8.self), seconds: seconds) else { return nil }
        return Finding(at: at, id: plan.sessionApp, decision: diagnosis, original: data)
    }
    // Called only after a tap on the game's own "Skip next time" button.
    func apply(_ finding: Finding) -> Bool {
        guard finding.decision == .offerDX,
              let again = inspect(finding.at, seconds: 20), again.decision == .offerDX,
              again.id == finding.id, again.original == finding.original,
              let updated = LaunchCore.picked(again.original, app: again.id) else { return false }
        do {
            try again.original.write(to: support.appendingPathComponent("BCDLauncher-before-choice.json"), options: .atomic)
            guard active() == finding.at, read(ledger, max: 1 << 20) == finding.original, absent(result) else { return false }
            try updated.write(to: ledger, options: .atomic)
            return read(ledger, max: 1 << 20) == updated
        } catch { return false }
    }
}

// 2026-12-18. A low request is an advisory, not proof that a session will fail.
// The allocator logs a size rounded down to MiB. Accept only a completed request
// belonging to the current, foreground BCD 1023 Wukong session.
extension LaunchFiles {
    private struct GameIdentity: Decodable {
        let program: String
        let title: String
        let build: String
    }
    func wukongRequest(_ started: Double, now: Double = Date().timeIntervalSince1970) -> Int? {
        guard started >= boot - 1, now >= started, now - started < 20,
              let bytes = read(marker, max: 8192),
              let game = try? JSONDecoder().decode(GameIdentity.self, from: bytes),
              game.build == "1023", game.program == "BlackMythWukong",
              ["Black Myth: Wukong","黑神话：悟空"].contains(game.title),
              let session = try? JSONDecoder().decode(LaunchCore.Marker.self, from: bytes),
              session.startedAt == started, active() == started,
              let payload = read(support.appendingPathComponent("jit-brk-last.txt"), max: 2048),
              let text = String(data: payload, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n")
        guard lines.count == 2, lines[0].hasPrefix("begin site=L"), lines[1].hasPrefix("returned ms="),
              let delay = Int(lines[1].dropFirst("returned ms=".count)), delay >= 0 else { return nil }
        let fields = lines[0].split(separator: " ")
        func value(_ key: String) -> Substring? {
            let matches = fields.filter { $0.hasPrefix(key + "=") }
            return matches.count == 1 ? matches[0].dropFirst(key.count + 1) : nil
        }
        guard value("region") == "C", let time = value("wall"), let epoch = Int(time),
              Double(epoch) >= started - 1, Double(epoch) <= now,
              let size = value("size"), size.hasSuffix("MB"), let mib = Int(size.dropLast(2)),
              (64...4096).contains(mib) else { return nil }
        return mib
    }

    // The three initial buffers require 48 MiB plus 48 KiB. A 64 MiB block will
    // not fit at exactly 112 MiB. Sizes are rounded down by the app.
    static func smallCodeRegion(_ size: Int) -> Bool { (64...112).contains(size) }
}

// Validate the effective pool from the log of this launch only. The debugger's
// requested size can differ from the region that Wine actually accepts.
// No address, filename, or log fragment is returned or persisted here.
extension LaunchFiles {
    static func effectiveCodeMiB(_ payload: Data) -> Int? {
        let ok = Data("[pool-low] madeira-bcd region C RX ".utf8)
        let refused = Data("[jit-pool] tail CAP: refusing ".utf8)
        if let header = payload.range(of: ok) {
            let tail = payload[header.upperBound...].prefix(384)
            guard let pos = tail.firstIndex(of: 10) else { return nil }
            let line = String(decoding: tail[..<pos], as: UTF8.self)
            guard let i = line.range(of: ") (", options: .backwards),
                  let j = line[i.upperBound...].range(of: " MB) at the pool"),
                  j.lowerBound > i.upperBound else { return nil }
            let size = line[i.upperBound..<j.lowerBound]
            guard (1...4).contains(size.utf8.count), size.utf8.allSatisfy({(48...57).contains($0)}),
                  let value = Int(size), (16...4096).contains(value) else { return nil }
            return value
        }
        // A large pool may also spill into the tail. Never treat a missing
        // receipt alone as proof. Require both the primary tail allocation
        // and its subsequent cap refusal, with no low-region activity.
        guard !payload.containsData("[pool-low] "),
              let begin = payload.range(of: Data("[jit-pool] tail EC_CODE ".utf8)),
              let fail = payload.range(of: refused), begin.lowerBound < fail.lowerBound,
              let end = payload[fail.upperBound...].prefix(256).firstIndex(of: 10) else { return nil }
        let line = String(decoding: payload[fail.upperBound..<end], as: UTF8.self)
        guard line.contains("so FEX halves down"), line.contains("cap 0x1000000") || line.contains("cap 0x800000") else { return nil }
        return 0
    }

    func confirmedCodeMiB(_ started: Double, now: Double = Date().timeIntervalSince1970) -> Int? {
        guard started >= boot - 1, now >= started, now - started < 245, active() == started,
              let markerData = read(marker, max:8192),
              let game = try? JSONDecoder().decode(GameIdentity.self, from: markerData),
              game.build == "1023", game.program == "BlackMythWukong",
              ["Black Myth: Wukong","黑神话：悟空"].contains(game.title) else { return nil }
        let folder = documents.appendingPathComponent("logs", isDirectory: true)
        let fm = FileManager.default
        guard let a = try? fm.attributesOfItem(atPath: folder.path),
              a[.type] as? FileAttributeType == .typeDirectory,
              let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        // The game entry may be a hard link to the current session log,
        // created at app launch before the user taps Play. Only the inode
        // referenced by the current foreground marker can qualify that way.
        // A separate file must be new. Never reuse a previous process log.
        guard let current = attrs(log)?[.systemFileNumber] as? NSNumber else { return nil }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier:"en_US_POSIX")
        stamp.calendar = Calendar(identifier:.gregorian)
        stamp.timeZone = TimeZone.current
        stamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        stamp.isLenient = false
        let prefix = "b1-Win64-Shipping.exe-"
        var capture: URL?
        for file in names where file.hasPrefix(prefix) && file.utf8.count == prefix.utf8.count + 23 {
            let suffix = file.dropFirst(prefix.count)
            guard suffix.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}\.txt$"#,options:.regularExpression) != nil else { continue }
            let url = folder.appendingPathComponent(file)
            guard let when = stamp.date(from: String(suffix.dropLast(4)))?.timeIntervalSince1970,
                  when >= started - 1, when <= now + 1,
                  let data = attrs(url),
                  let index = data[.systemFileNumber] as? NSNumber,
                  let created = (data[.creationDate] as? Date)?.timeIntervalSince1970,
                  let changed = (data[.modificationDate] as? Date)?.timeIntervalSince1970,
                  (created >= started - 0.5 || index == current), created <= now + 1, changed >= started - 0.5, changed <= now + 1 else {continue}
            if capture != nil { return nil }
            capture = url
        }
        guard let url = capture, let first = attrs(url)?[.systemFileNumber] as? NSNumber,
              let bytes = read(url,max:512 << 10,prefix:true),
              let final = attrs(url)?[.systemFileNumber] as? NSNumber, first == final,
              active() == started, attrs(log)?[.systemFileNumber] as? NSNumber == current,
              read(marker,max:8192) == markerData else {return nil}
        return Self.effectiveCodeMiB(bytes)
    }
}
private extension Data {
    func containsData(_ s: String) -> Bool { range(of: Data(s.utf8)) != nil }
}

