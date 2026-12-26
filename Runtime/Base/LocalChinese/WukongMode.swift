// SPDX-License-Identifier: GPL-3.0-only
// User-selectable per-game UE option. The default never writes a file.
// Use only on the serial launcher queue, outside an active session.
import Foundation

struct WukongMode {
    static let key = "BCDLocalWukongMode"
    static let path = "wine/drive_c/users/mobile/AppData/Local/b1/Saved/Config/Windows/Engine.ini"
    static let saved = "BCD-Wukong-Engine-v1.original"
    enum Choice: String { case keep, fast, game }
    enum Outcome: String { case kept, enabled, restored, unchanged, busy, missing, conflict, failed }
    let documents, support: URL
    private var file: URL { documents.appendingPathComponent(Self.path) }
    private var copy: URL { support.appendingPathComponent(Self.saved) }
    private var marker: URL { support.appendingPathComponent("bcd-session-open.json") }
    private func attributes(_ u: URL) -> [FileAttributeKey:Any]? {
        try? FileManager.default.attributesOfItem(atPath:u.path)
    }
    private func absent(_ u: URL) -> Bool {
        do { _ = try FileManager.default.attributesOfItem(atPath:u.path); return false }
        catch let e as NSError { return e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError }
    }
    private func regular(_ u: URL) -> Data? {
        guard let a=attributes(u), a[.type] as? FileAttributeType == .typeRegular,
              let n=a[.size] as? NSNumber, (100...66000).contains(n.intValue),
              (a[.referenceCount] as? NSNumber)?.intValue == 1,
              let f=try? FileHandle(forReadingFrom:u) else {return nil}
        defer {try? f.close()}
        guard let b=try? f.read(upToCount:66001), b.count == n.intValue else {return nil}
        return b
    }
    private func directoriesOK() -> Bool {
        // Reject redirects anywhere below the two fixed container roots.
        var q=documents
        for piece in Self.path.split(separator:"/").dropLast() {
            q.appendPathComponent(String(piece))
            guard attributes(q)?[.type] as? FileAttributeType == .typeDirectory else {return false}
        }
        return attributes(support)?[.type] as? FileAttributeType == .typeDirectory
    }
    static func versions(_ b: Data) -> (Data,Data)? {
        guard (100..<65536).contains(b.count), !b.contains(0), let raw=String(data:b, encoding:.utf8),
              raw.contains("[Core.System]") else { return nil }
        let compact=raw.lowercased().filter { !$0.isWhitespace }
        guard !compact.contains("[systemsettings]"), !compact.contains("d3d12.residencymanagement") else {return nil}
        let e=raw.contains("\r\n") ? "\r\n" : "\n"
        let section="[SystemSettings]"+e+"D3D12.ResidencyManagement=0"+e
        // UE may move the added blank line to the end of the appended section.
        let suffix = raw.hasSuffix(e) ? "" : e
        return (b+Data((suffix+e+section).utf8), b+Data((suffix+section+e).utf8))
    }
    func apply(_ choice: Choice) -> Outcome {
        guard choice != .keep else {return .kept}
        guard absent(marker) else {return .busy}
        guard directoriesOK(), !absent(file) else {return .missing}
        guard let live=regular(file) else {return .conflict}
        let base: Data
        if absent(copy) {
            if choice == .game {return Self.versions(live) == nil ? .conflict : .unchanged}
            guard Self.versions(live) != nil else {return .conflict}
            base=live
            do {try base.write(to:copy, options:.withoutOverwriting)}
            catch {return .failed}
        } else {
            guard let old=regular(copy) else {return .conflict}
            base=old
        }
        guard let (fast,normalized)=Self.versions(base), live==base || live==fast || live==normalized else {
            return .conflict
        }
        let wantFast=choice == .fast
        if (live != base)==wantFast {return .unchanged}
        let target=wantFast ? fast : base
        guard directoriesOK(), regular(copy)==base, regular(file)==live else {return .conflict}
        guard absent(marker) else {return .busy}
        do {try target.write(to:file, options:.atomic)}
        catch {return .failed}
        guard regular(file)==target else {return .failed}
        return wantFast ? .enabled : .restored
    }
}
