// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// The app link only means that LocalDevVPN has been asked to act. It does
/// not acknowledge anything about the tunnel, which can still be starting.
enum DeckVPNPlan {
    static let thirdPartyKey = "GLaDiOS.JIT.thirdPartyLoopback.v1"

    // A user-managed route is never classified as .local. That value lets
    // the regular launch flow take ownership and disconnect a VPN.
    struct ReflectedRoute: Equatable, Sendable {
        let interface: String
        let address: String

        init?(interface: String, address: String, isVPN: Bool) {
            guard isVPN, !interface.isEmpty, interface != "?", !address.isEmpty,
                  address != "0.0.0.0", address != DeckLoopback.peer else { return nil }
            self.interface = interface
            self.address = address
        }

        enum Failure: Error { case missingVPN, noReflection, changed, noService }

        /// Only a connection reflected back into this process can qualify a
        /// nonstandard VPN route. Check again around the fixed device service.
        static func verify(current: () -> Self?, reflect: (String) -> Bool,
                           service: (Self) -> Bool) throws -> Self {
            guard let route = current() else { throw Failure.missingVPN }
            guard reflect(route.address) else { throw Failure.noReflection }
            guard current() == route else { throw Failure.changed }
            guard service(route) else { throw Failure.noService }
            guard current() == route else { throw Failure.changed }
            return route
        }
    }

    enum Route: Equatable, Sendable {
        case direct, local, otherVPN, unknown

        static func classify(isVPN: Bool, address: String, identified: Bool) -> Self {
            guard identified else { return .unknown }
            guard isVPN else { return .direct }
            // Only adopt the stock LocalDevVPN endpoint. Work tunnels and
            // experimental WireGuard configurations can share the same subnet.
            return address == DeckLoopback.host ? .local : .otherVPN
        }
    }

    // Shortcuts are user-owned and bound by name. Keep both actions on the
    // same generation, even if an existing user toggles automation off and on.
    static func shortcutBrand(_ defaults: UserDefaults = .standard) -> String {
        defaults.object(forKey: "iDeck.JIT.wireguard.automatic.v1") == nil ? "GLaDiOS" : "iDeck"
    }
    // Preserve the exact names of existing shortcuts. New installs pin
    // the spelling once, before the first opt-in to WireGuard automation.
    private static let languageKey = "GLaDiOS.JIT.shortcutLanguage"
    static func shortcutLanguage(_ defaults: UserDefaults, current: DeckLanguage = .current) -> DeckLanguage {
        if shortcutBrand(defaults) == "iDeck" { return .chinese }
        if let saved = defaults.string(forKey: languageKey), let language = DeckLanguage(rawValue: saved) {
            return language
        }
        return defaults.object(forKey: "GLaDiOS.JIT.wireguard.automatic.v1") == nil ? current : .chinese
    }

    static func rememberShortcutLanguage(_ defaults: UserDefaults = .standard, current: DeckLanguage = .current) {
        guard defaults.object(forKey: languageKey) == nil, shortcutBrand(defaults) != "iDeck" else { return }
        defaults.set(shortcutLanguage(defaults, current: current).rawValue, forKey: languageKey)
    }

    static func shortcutPair(_ defaults: UserDefaults = .standard) -> String {
        guard shortcutBrand(defaults) != "iDeck" else {
            return deckText("原有的连接和断开", "the original connect and disconnect shortcuts")
        }
        let first = Action.connect.shortcutName(defaults)
        let second = Action.disconnect.shortcutName(defaults)
        return deckText("「\(first)」和「\(second)」", "“\(first)” and “\(second)”")
    }
    static func shortcutGuide(_ defaults: UserDefaults = .standard) -> String {
        let action = shortcutBrand(defaults) == "GLaDiOS"
            ? deckText("请先在「快捷指令」中创建\(shortcutPair(defaults))。", "Create \(shortcutPair(defaults)) in Shortcuts first. ")
            : deckText("请沿用升级前的两条快捷指令，保留原名称。", "Keep both shortcuts from your previous installation with their original names. ")
        return action + deckText("分别用系统「设定 VPN」连接和断开本机环回配置。", "Use Set VPN to connect and disconnect the local loopback configuration, respectively.")
    }
    static var automaticKey: String { shortcutBrand() + ".JIT.wireguard.automatic.v1" }

    enum Action: String, Sendable {
        case connect = "enable"
        case disconnect = "disable"
        var url: URL {
            // Only constant, locally chosen actions. Never copy arguments from
            // an incoming URL or pass a game name, pairing, or token here.
            URL(string: "localdevvpn://\(rawValue)?scheme=\(DeckVPNPlan.callback)")!
        }

        // Optional for WireGuard users without the network-extension grant.
        // Each shortcut consists of a single system Set VPN action bound to
        // the user's own loopback profile. No Cellular Data or global VPN rule.
        func shortcutName(_ defaults: UserDefaults) -> String {
            let brand = DeckVPNPlan.shortcutBrand(defaults)
            switch DeckVPNPlan.shortcutLanguage(defaults) {
            case .english: return brand + (self == .connect ? " Connect" : " Disconnect")
            case .chinese: return brand + (self == .connect ? " 连接" : " 断开")
            }
        }

        func shortcutURL(_ defaults: UserDefaults = .standard) -> URL {
            var c = URLComponents()
            c.scheme = "shortcuts"
            c.host = "x-callback-url"
            c.path = "/run-shortcut"
            c.queryItems = [
                URLQueryItem(name:"name",value:shortcutName(defaults)),
                URLQueryItem(name:"x-success",value:DeckVPNPlan.callback + "://done"),
                URLQueryItem(name:"x-error",value:DeckVPNPlan.callback + "://failed"),
                URLQueryItem(name:"x-cancel",value:DeckVPNPlan.callback + "://cancel")
            ]
            return c.url!
        }
    }

    static let callback = "ideckjitreturn"
    static func isReturn(_ url: URL) -> Bool {
        url.absoluteString.lowercased() == callback + "://"
    }

    static func managesPlay(enabled: Bool, installed: Bool, builtIn: Bool, paired: Bool,
                            wireGuard: Bool, inContainer: Bool, shortcuts: Bool = false) -> Bool {
        enabled && (wireGuard ? shortcuts : installed) && builtIn && paired && !inContainer
    }

    enum Link: String, Sendable {
        case unavailable, disconnected, connecting, connected, disconnecting
        var active: Bool { self == .connecting || self == .connected }
    }
    enum NativeStep: Equatable {
        case start, wait, ready, conflict, ended
    }
    /// Ownership comes from NETunnelProviderManager, never from an IP match.
    /// A prior independent LocalDevVPN session must be closed by its own app.
    static func nativeStep(link: Link, route: Route, requested: Bool, reachable: Bool) -> NativeStep {
        switch link {
        case .connecting, .disconnecting: return .wait
        case .connected:
            if route == .otherVPN { return .conflict }
            return route == .local && reachable ? .ready : .wait
        case .disconnected, .unavailable:
            if requested { return .ended }
            if route == .otherVPN || route == .local { return .conflict }
            return route == .unknown ? .wait : .start
        }
    }

    enum Decision: Equatable {
        case open, wait, verified, conflict, timedOut
    }

    /// Only inspect the data path once GLaDiOS is active again. A missing
    /// route during a network transition is not proof of disconnection.
    struct Exchange {
        let action: Action
        let started: TimeInterval
        private(set) var requests = 0
        private var requestAt: TimeInterval?
        private var returnedAt: TimeInterval?
        private var clearAt: TimeInterval?
        private var lastTime: TimeInterval?

        init(_ action: Action, now: TimeInterval) {
            self.action = action
            started = now
        }

        mutating func next(now: TimeInterval, active: Bool, returned: Bool,
                           route: Route, reachable: Bool) -> Decision {
            guard now >= (lastTime ?? started), now - started < 13 else { return .timedOut }
            lastTime = now
            guard active else { clearAt = nil; return .wait }
            if let sent = requestAt, returnedAt == nil {
                guard returned else { return now - sent < 7 ? .wait : .timedOut }
                returnedAt = now
            }
            if route == .otherVPN { return .conflict }
            if route == .unknown { clearAt = nil; return .wait }

            if action == .connect {
                if route == .local {
                    return reachable ? .verified : .wait
                }
                if requests != 0 { return .wait }
            } else {
                if route == .direct {
                    if let clearAt, now - clearAt >= 0.20 { return .verified }
                    if clearAt == nil { clearAt = now }
                    return .wait
                }
                clearAt = nil
                // A cold LocalDevVPN can receive disable before loading its
                // existing configuration. Retry once, only with positive
                // evidence that the same local route is still present.
                if requests > 0 {
                    guard requests == 1, let back = returnedAt, now - back >= 1.2 else { return .wait }
                }
            }
            requests += 1
            requestAt = now
            returnedAt = nil
            return .open
        }
    }
}

/// UI policy is deliberately separate from transport ownership. Tapping a
/// one-time connection must not change the persistent automatic preference.
enum DeckJITPrompt: Equatable {
    case enable, connectAutomatically, connectOnce, pair, needsVPN, occupied, busy

    static func action(builtIn: Bool, paired: Bool, busy: Bool, connected: Bool,
                       automatic: Bool, available: Bool, conflict: Bool,
                       manualProvider: Bool, thirdParty: Bool = false) -> Self {
        if busy { return .busy }
        if builtIn && !paired { return .pair }
        if !builtIn || thirdParty { return .enable }
        if conflict { return .occupied }
        if connected { return .enable }
        if automatic && available { return .connectAutomatically }
        if manualProvider || !available { return .needsVPN }
        return .connectOnce
    }
    var title:String {
        switch self {
        case .enable: deckText("开启 JIT", "Enable JIT")
        case .connectAutomatically: deckText("连接并开启 JIT", "Connect & Enable JIT")
        case .connectOnce: deckText("连接 VPN 并开启 JIT", "Connect VPN & Enable JIT")
        case .pair: deckText("查看配对步骤", "View Pairing Steps")
        case .needsVPN: deckText("查看 VPN 连接方法", "How to Connect the VPN")
        case .occupied: deckText("检查 VPN 连接", "Check VPN Connection")
        case .busy: deckText("正在连接…", "Connecting…")
        }
    }
    var note:String? {
        switch self {
        case .enable,.busy:nil
        case .connectAutomatically:deckText("将自动连接本机 VPN。也可直接点「开始游戏」，代码区就绪后会自动断开。",
                "The local VPN will connect automatically. You can also tap Play. The VPN disconnects once code space is ready.")
        case .connectOnce:deckText("自动管理已关闭。可只连接这一次，也可以在下方开启自动管理。手动连接后请自行断开。",
                "Automatic management is off. Connect once or enable automatic management below. Disconnect manually after a manual connection.")
        case .pair:deckText("请先在「设备配对」中配对此设备，或导入本机的配对文件。", "Pair this device under Device Pairing or import its pairing file first.")
        case .needsVPN:deckText("请在本页的本地连接设置中准备好 LocalDevVPN 或 WireGuard，再开启 JIT。",
                "Set up LocalDevVPN or WireGuard under Local Connection on this page before enabling JIT.")
        case .occupied:deckText("其他 VPN 正在使用中。若支持本机环回，可在「本地连接」打开「第三方 VPN 环回」。否则请暂停该 VPN 后再试。",
            "Another VPN is active. If it supports local loopback, enable Third-party VPN Loopback under Local Connection. Otherwise, pause that VPN and try again.")
        }
    }
}
