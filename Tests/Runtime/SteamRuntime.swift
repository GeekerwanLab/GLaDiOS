// SPDX-License-Identifier: GPL-3.0-only
import Foundation

@main struct SteamRuntimeTest {
    typealias Runtime = DeckSteamRuntime
    static let fm = FileManager.default
    static func check(_ test: @autoclosure () throws -> Bool, line: UInt = #line) rethrows {
        let ok = try test()
        precondition(ok, "Steam runtime check failed at line \(line)")
    }

    static func main() throws {
        let env = ["MADEIRA_STEAM_HOST_APPID": "4115450", "MADEIRA_DOCK_SESSION": "1",
                   "MADEIRA_STEAM_HOST_LAUNCH": "1", "MADEIRA_EXE": "explorer.exe"]
        func accepts(_ changes: [String: String] = [:]) -> Bool {
            Runtime.accepts { changes[$0] ?? env[$0] }
        }
        check(accepts())
        check(accepts(["MADEIRA_WINE_VCRT": "0"]))
        for key in env.keys { check(!accepts([key: ""])) }
        check(!accepts(["MADEIRA_EXE": "setup.exe"]))
        check(!accepts(["MADEIRA_STEAM_HOST_APPID": "2358720"]))
        check(!accepts(["MADEIRA_WINE_VCRT": "1"]))
        check(!accepts(["MADEIRA_DOCK_INSTALLS_SESSION": "1"]))
        check(Runtime.files.count == 9 && Set(Runtime.files.map(\.name)).count == 9)

        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let sys = root.appendingPathComponent("drive_c/windows/sysx64")
        let builtin = root.appendingPathComponent("arm64ec-windows")
        let other = root.appendingPathComponent("test")
        let cache = root.appendingPathComponent("Caches")
        for path in [sys, builtin, other, cache] {
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: root) }
        try check(try Runtime.payload(prefix: root, caches: cache) == nil)
        for file in Runtime.files {
            let target = builtin.appendingPathComponent(file.name)
            try Data([0]).write(to: target)
            try Data([1]).write(to: other.appendingPathComponent(file.name))
            try fm.createSymbolicLink(at: sys.appendingPathComponent(file.name), withDestinationURL: target)
        }
        func verifyLinks(_ to: URL) throws {
            for file in Runtime.files {
                let link = sys.appendingPathComponent(file.name)
                try check(try fm.destinationOfSymbolicLink(atPath: link.path) == to.appendingPathComponent(file.name).path)
            }
        }
        let last = sys.appendingPathComponent(Runtime.files.last!.name)
        try fm.removeItem(at: last)
        try fm.createSymbolicLink(at: last, withDestinationURL: other.appendingPathComponent("custom.dll"))
        try check(try !Runtime.link(prefix: root, bundle: root, payload: other))
        try fm.removeItem(at: last)
        try fm.createSymbolicLink(at: last, withDestinationURL: builtin.appendingPathComponent(last.lastPathComponent))
        try verifyLinks(builtin)
        var calls = 0
        let interrupted = try Runtime.link(prefix: root, bundle: root, payload: other) { a, b in
            calls += 1
            return calls < 6 && renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
        }
        check(!interrupted && calls == 6)
        try verifyLinks(builtin)
        try check(try Runtime.link(prefix: root, bundle: root, payload: other))
        try verifyLinks(other)
        try check(try fm.contentsOfDirectory(atPath: sys.deletingLastPathComponent().path) == ["sysx64"])
        check(!Runtime.valid(other))
        print("PASS Steam VC++ scope, existing overrides and rollback")
        if let source = ProcessInfo.processInfo.environment["IDECK_TEST_VC_REDIST"] {
            try extraction(URL(fileURLWithPath: source), root, cache)
        }
    }

    // Optional local fixture from Steamworks. Tests never fetch or ship it.
    static func extraction(_ source: URL, _ root: URL, _ cache: URL) throws {
        let installer = root.appendingPathComponent(Runtime.installer)
        try fm.createDirectory(at: installer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: installer, withDestinationURL: source)
        try check(try Runtime.payload(prefix: root, caches: cache) == nil)
        try fm.removeItem(at: installer)
        try fm.copyItem(at: source, to: installer)
        guard let dir = try Runtime.payload(prefix: root, caches: cache) else { fatalError("Missing payload") }
        check(Runtime.valid(dir))
        try check(try fm.contentsOfDirectory(atPath: dir.path).count == Runtime.files.count)
        try fm.removeItem(at: installer)
        try check(try Runtime.payload(prefix: root, caches: cache) == dir)
        let member = dir.appendingPathComponent("msvcp140.dll")
        func flip(_ path: URL) throws {
            var bytes = try Data(contentsOf: path)
            bytes[0] ^= 1
            try bytes.write(to: path)
        }
        try flip(member)
        check(!Runtime.valid(dir))
        try fm.copyItem(at: source, to: installer)
        try flip(installer)
        check((try? Runtime.payload(prefix: root, caches: cache)) == nil)
        check(!Runtime.valid(dir))
        try flip(installer)
        try check(try Runtime.payload(prefix: root, caches: cache) == dir)
        check(Runtime.valid(dir))
        // Exercise the exported entry point with the same spelling of the
        // bundle path in both the caller and the freshly-created links.
        let bundle = root.appendingPathComponent("Alias.app")
        try fm.createSymbolicLink(at: bundle, withDestinationURL: root)
        let sys = root.appendingPathComponent("drive_c/windows/sysx64")
        for file in Runtime.files {
            let dst = sys.appendingPathComponent(file.name)
            try fm.removeItem(at: dst)
            let target = bundle.appendingPathComponent("arm64ec-windows").appendingPathComponent(file.name)
            try fm.createSymbolicLink(at: dst, withDestinationURL: target)
        }
        setenv("MADEIRA_STEAM_HOST_APPID", "4115450", 1)
        setenv("MADEIRA_DOCK_SESSION", "1", 1)
        setenv("MADEIRA_STEAM_HOST_LAUNCH", "1", 1)
        setenv("MADEIRA_EXE", "explorer.exe", 1)
        unsetenv("MADEIRA_DOCK_INSTALLS_SESSION")
        unsetenv("MADEIRA_WINE_VCRT")
        guard let selection = ideckSteamRuntime(root.path, bundle.path, cache.path) else { fatalError("No selection") }
        defer { free(selection) }
        check(String(cString: selection) == dir.path)
        for file in Runtime.files {
            let dst = sys.appendingPathComponent(file.name)
            try check(try fm.destinationOfSymbolicLink(atPath: dst.path) == dir.appendingPathComponent(file.name).path)
        }
        print("PASS Steamworks VC++ offline extraction, pinned hashes and cache repair")
    }
}
