// SPDX-License-Identifier: GPL-3.0-only
// Added by GLaDiOS, 2026-12-23. Uses the player's Steamworks redistributable.
// Neither the prefix's shared VC++ installation nor the game tree is edited.
import Foundation

enum DeckSteamRuntime {
    private static let package = URL(string: "https://download.visualstudio.microsoft.com/download/pr/98bcc84f-0a9c-417c-a681-d88411dbb90f/7ACA0477C32519E54D888102ECF02495C8C05F83D61858A73BF75958DDC29835/VC_redist.x64.exe")!
    static let installer = "drive_c/Program Files (x86)/Steam/steamapps/common/Steamworks Shared/_CommonRedist/vcredist/2022/VC_redist.x64.exe"
    static let version = "14.52.37025.0"

    // Hash the nine files as well as the signed package. Never reuse stale
    // Wine/ARM64EC DLLs next to native x64 MSVCP140 or VCRUNTIME140.
    static let files: [(name: String, size: Int, sha: String)] = [
        ("concrt140.dll", 367976, "7707c325b7cc7a238b6d49113415606095d34b71fd87d9bd0fa02c4996cf0a0e"),
        ("msvcp140.dll", 652224, "dc1a23807996fa7876a73df67568e1d447e11c100bdcd55bd93c16102b342264"),
        ("msvcp140_1.dll", 35688, "bc62834072e3e2174924d486140e2dc4cac49f051122146a26373bcefc7404ee"),
        ("msvcp140_2.dll", 271728, "04f59ef26e5b13b0cacf3eb23b4cb31bb6eb6f82d488bb9621787f9fd291a95e"),
        ("msvcp140_atomic_wait.dll", 58816, "060d73773fe26183a3ec3bc4dc2e3c0823d64699abb12a599f8a3793e16e968b"),
        ("msvcp140_codecvt_ids.dll", 31168, "a60dae421c4bc9f027a62096452082b42cc426ad3312c6ba4f3cf68ec9ab4032"),
        ("vcomp140.dll", 213872, "d5ef4be381928612d118ada9aa8700bd2e23d46abe1124d7ec716897cf1b2012"),
        ("vcruntime140.dll", 176496, "79fff492268d30dd8a9b0d36ad40f9fb1128fe9c94f3b1fb5059f31a38584055"),
        ("vcruntime140_1.dll", 50624, "6355ae86da8aa1ae02abd22dec90ef1cf84157eb208312380674dfe056912a47"),
    ]
    private static let fm = FileManager.default

    static func accepts(_ env: (String) -> String?) -> Bool {
        env("MADEIRA_STEAM_HOST_APPID") == "4115450" &&
        env("MADEIRA_DOCK_SESSION") == "1" && env("MADEIRA_STEAM_HOST_LAUNCH") == "1" &&
        env("MADEIRA_EXE") == "explorer.exe" && env("MADEIRA_DOCK_INSTALLS_SESSION") != "1" &&
        ["", "0"].contains(env("MADEIRA_WINE_VCRT") ?? "")
    }

    private static func regular(_ url: URL, size: Int) -> Bool {
        guard url.resolvingSymlinksInPath().path == url.path,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]) else { return false }
        return info.isRegularFile == true && info.isSymbolicLink == false && info.fileSize == size
    }

    static func valid(_ root: URL) -> Bool {
        files.allSatisfy { file in
            let url = root.appendingPathComponent(file.name)
            return regular(url, size: file.size) && (try? WineMonoInstaller.sha256(of: url)) == file.sha
        }
    }

    private static func swap(_ a: URL, _ b: URL) -> Bool {
        renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0
    }

    // Extract only on a cache miss, using the launcher's existing archive
    // parser. Take a private copy before validation in case Steam updates.
    static func payload(prefix: URL, caches: URL) throws -> URL? {
        let dir = caches.appendingPathComponent("iDeck-VC-\(version)", isDirectory: true)
        if valid(dir) { return dir }
        let source = prefix.appendingPathComponent(installer)
        guard regular(source, size: 18_863_152), VCRuntimeSource.isAllowed(package),
              VCRuntimeSource.expectedSHA256(in: package) != nil else { return nil }
        let temp = caches.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let copy = temp.appendingPathComponent("VC_redist.x64.exe")
        try fm.copyItem(at: source, to: copy)
        guard regular(copy, size: 18_863_152),
              try VCRuntimeInstaller.install(installer: copy, downloadedFrom: package, root: temp, package: .x64) == version else { return nil }
        let extracted = VCRuntimeInstaller.folder(in: temp)
        let selected = temp.appendingPathComponent("selected", isDirectory: true)
        try fm.createDirectory(at: selected, withIntermediateDirectories: false)
        for file in files {
            try fm.moveItem(at: extracted.appendingPathComponent(file.name), to: selected.appendingPathComponent(file.name))
        }
        guard valid(selected) else { return nil }
        if fm.fileExists(atPath: dir.path) {
            guard dir.resolvingSymlinksInPath().path == dir.path,
                  try Set(fm.contentsOfDirectory(atPath: dir.path)).isSubset(of: Set(files.map(\.name))),
                  swap(selected, dir) else { return nil }
        } else {
            try fm.moveItem(at: selected, to: dir)
        }
        return dir
    }

    // The standard prefix builder recreates sysx64 from the app bundle
    // before every session. Replace only its exact, freshly created links.
    static func link(prefix: URL, bundle: URL, payload: URL,
                     exchange: (URL, URL) -> Bool = swap) throws -> Bool {
        let sys = prefix.appendingPathComponent("drive_c/windows/sysx64", isDirectory: true)
        let builtin = bundle.appendingPathComponent("arm64ec-windows", isDirectory: true)
        guard sys.resolvingSymlinksInPath().path == sys.path else { return false }
        let stage = sys.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var links: [(URL, URL)] = []
        for file in files {
            let dst = sys.appendingPathComponent(file.name)
            let expected = builtin.appendingPathComponent(file.name)
            guard try fm.destinationOfSymbolicLink(atPath: dst.path) == expected.path else { return false }
            let src = stage.appendingPathComponent(file.name)
            try fm.createSymbolicLink(at: src, withDestinationURL: payload.appendingPathComponent(file.name))
            links.append((src, dst))
        }
        for (index, pair) in links.enumerated() {
            if exchange(pair.0, pair.1) { continue }
            for (a, b) in links.prefix(index).reversed() { _ = swap(a, b) }
            return false
        }
        return true
    }
}

@_cdecl("ideck_steam_runtime")
public func ideckSteamRuntime(_ prefix: UnsafePointer<CChar>, _ bundle: UnsafePointer<CChar>,
                              _ caches: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    guard DeckSteamRuntime.accepts({ name in getenv(name).map { String(cString: $0) } }) else { return nil }
    func url(_ path: UnsafePointer<CChar>) -> URL {
        URL(fileURLWithPath: String(cString: path), isDirectory: true).resolvingSymlinksInPath()
    }
    let root = url(prefix)
    // Match the exact NSBundle path used by the prefix builder. Foundation
    // can shorten /private/var to /var when resolving the directory.
    let originalBundle = URL(fileURLWithPath: String(cString: bundle), isDirectory: true)
    guard let selected = try? DeckSteamRuntime.payload(prefix: root, caches: url(caches)),
          (try? DeckSteamRuntime.link(prefix: root, bundle: originalBundle, payload: selected)) == true else { return nil }
    return strdup(selected.path)
}
