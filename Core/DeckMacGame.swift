// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Steam download platform and executable compatibility are independent.
enum DeckMacGame {
    static func lists(_ value: String, _ token: String) -> Bool {
        value.split(separator: ",").contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == token
        }
    }

    static func advertisesArm(os: String, extended: String) -> Bool {
        lists(os, "macos") && lists(extended, "macosapplesilicon")
    }

    /// Steam launch entries can name the .app or the executable inside it.
    /// This is a comparison key only. Never use a path from PICS for I/O.
    static func bundle(_ launch: String) -> String? {
        var path = launch.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("./") { path.removeFirst(2) }
        guard !path.contains(":"), path.utf8.count <= 1024,
              !path.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
        // Steam may use lowercase "contents" even when the depot has
        // Contents. Fold just the markers and preserve the bundle key.
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let end = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") && $0.count > 4 }),
              end == parts.count - 1 || (end == parts.count - 4 &&
                  parts[end + 1].lowercased() == "contents" && parts[end + 2].lowercased() == "macos") else { return nil }
        return parts[...end].joined(separator: "/")
    }

    // This is only a lookup key. A launch must still resolve it to
    // exactly one regular file in the authorized depot manifests.
    enum Entry: Hashable, Sendable {
        case application(String)
        case standalone(String)

        init?(_ executable: String) {
            if let name = DeckMacGame.bundle(executable) {
                self = .application(name)
                return
            }
            var name = executable.replacingOccurrences(of: "\\", with: "/")
            if name.hasPrefix("./") { name.removeFirst(2) }
            guard !name.isEmpty, name.utf8.count <= 255, !name.hasPrefix("."),
                  !name.contains("/"), !name.contains(":"), !name.lowercased().hasSuffix(".exe"),
                  !name.lowercased().hasSuffix(".app"),
                  !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
            self = .standalone(name)
        }
    }

    /// Values come from a compiled-in port or a built-in JIT profile.
    /// A depot ID can survive many releases. Pin the public manifest too.
    struct Build: Hashable, Codable, Sendable {
        let appID: UInt32
        let buildID: UInt32
        let depotID: UInt32
        let manifestID: UInt64
        let bundle: String

        var valid: Bool {
            appID > 0 && buildID > 0 && depotID > 0 && manifestID > 0 &&
            DeckMacGame.bundle(bundle) == bundle
        }
    }

    enum Engine: String, Sendable {
        case generic, unity, godot, unreal
    }

    // A packaged Unreal project can use any executable name. Match
    // its staged engine and project together in the selected bundle.
    // Use only the manifest. Never scan the disk or parse a pak.
    struct EngineLayout {
        enum Kind: Equatable {
            case directory, link, file(UInt64)
        }
        private let stagedPrefix: String
        private let offset: Int
        private var engineRoot: Substring?
        private var project: Substring?
        private var packRoot: Substring?
        private var ambiguous = false

        init(prefix: String) {
            stagedPrefix = prefix + "UE"
            offset = prefix.count
        }

        // The caller already checked manifest paths, including implicit
        // directories. Some engines store the actual libraries elsewhere.
        mutating func include(_ filename: String, _ kind: Kind) {
            guard !ambiguous, offset > 0, filename.hasPrefix(stagedPrefix) else { return }
            let path = filename.dropFirst(offset)
            guard path.hasSuffix(".pak") || path.hasPrefix("UE/Engine/") || path.hasPrefix("UE4/Engine/") else { return }
            let parts = path.split(separator: "/", maxSplits: 5, omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[0] == "UE" || parts[0] == "UE4" else { return }
            if parts[1] == "Engine" {
                guard parts[2] == "Binaries", parts[3] == "ThirdParty",
                      parts.count > 4 || kind == .directory else { return }
                if let engineRoot, engineRoot != parts[0] { ambiguous = true }
                engineRoot = parts[0]
            } else if parts.count == 5, parts[2] == "Content", parts[3] == "Paks",
                      case let .file(size) = kind, size > 0,
                      parts[4].count > 4, parts[4].hasSuffix(".pak") {
                if let packRoot, packRoot != parts[0] || project != parts[1] { ambiguous = true }
                packRoot = parts[0]
                project = parts[1]
            }
        }

        func engine(linked: [String], godot: Bool) -> Engine {
            if linked.contains(where: { $0 == "Frameworks/UnityPlayer.dylib" ||
                $0.hasSuffix("/Frameworks/UnityPlayer.dylib") }) { return .unity }
            if godot { return .godot }
            if !ambiguous, let engineRoot, engineRoot == packRoot { return .unreal }
            return .generic
        }
    }

    enum Platform: String, Codable, Sendable {
        case windows, macos
    }

    /// A paused transfer and a completed install both own their directory.
    /// Changing a preference or updating GLaDiOS must never silently turn
    /// an update into a cross-platform install.
    static func select(installed: Platform?, partial: Platform?, macReady: Bool,
                       windowsAvailable: Bool, windowsRequested: Bool = false) -> Platform? {
        if let installed, let partial, installed != partial { return nil }
        switch installed ?? partial {
        case .windows: return windowsAvailable ? .windows : nil
        case .macos: return macReady ? .macos : nil
        case nil:
            if windowsRequested && windowsAvailable { return .windows }
            if macReady { return .macos }
            return windowsAvailable ? .windows : nil
        }
    }
}
