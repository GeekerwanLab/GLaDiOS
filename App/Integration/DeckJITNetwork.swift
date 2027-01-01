// SPDX-License-Identifier: GPL-3.0-only
#if !BCD_PREVIEW
import SwiftUI
import NetworkExtension

extension DeckVPNPlan.ReflectedRoute {
    static func current() -> Self? {
        guard let route = LoopbackProbe.route() else { return nil }
        return Self(interface:route.interface, address:route.address, isVPN:route.isVPN)
    }

    static func check() throws -> Self {
        try verify(current:current, reflect:{
            DeckLoopbackProof.verify(localAddress:$0, timeout:1.5)
        }, service:{
            DeckLoopbackProof.serviceAvailable(localAddress:$0.address, timeout:0.6)
        })
    }
}

extension DeckVPNPlan.ReflectedRoute.Failure: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingVPN:
            deckText("请先在第三方 VPN 中开启本机环回并连接，确认 10.7.0.1/32 走该 VPN。",
                     "Enable loopback in your VPN, connect it, and make sure it handles 10.7.0.1/32.")
        case .noReflection:
            deckText("未收到本机回送。请确认 VPN 支持将 10.7.0.1/32 的流量送回本机。仅设置直连或代理规则无法建立环回。",
                     "No traffic returned to this device. Your VPN must reflect 10.7.0.1/32 locally. A direct or proxy rule alone won’t do this.")
        case .changed:
            deckText("验证期间 VPN 连接已变化，请重新测试。", "The VPN changed during verification. Test again.")
        case .noService:
            deckText("环回已通过，但本机服务未响应。请打开 Wi-Fi 并检查开发者模式后重试。",
                     "Loopback works, but the device service didn’t respond. Check Wi-Fi and Developer Mode, then try again.")
        }
    }
}

enum DeckVPNError: Error, LocalizedError {
    case unavailable, busy, conflict, unreachable, stillConnected, interrupted, configuration, duplicate, foreground, cellular, shortcuts
    var errorDescription: String? {
        switch self {
        case .shortcuts: return deckText("请检查\(DeckVPNPlan.shortcutPair())快捷指令，确认都指向本机环回配置。", "Check that both shortcuts, \(DeckVPNPlan.shortcutPair()), use the local loopback VPN.")
        case .unavailable: return deckText("未找到 LocalDevVPN。请安装后重试，或在「设置 › JIT 与 VPN」选择其他连接方式。",
                "LocalDevVPN isn’t installed. Install it and try again, or choose another method in Settings › JIT & VPN.")
        case .busy: return deckText("本地连接正在切换，请稍后再试。", "The local connection is changing. Try again in a moment.")
        case .conflict: return deckText("检测到已有 VPN 连接。请先断开它，GLaDiOS 会保留原有配置。", "A VPN is already connected. Disconnect it first. GLaDiOS will keep its configuration.")
        case .unreachable: return deckText("本机 JIT 通道未就绪。请检查 Wi-Fi 及本地网络权限，再点「开始游戏」。",
                "The local JIT connection isn’t ready. Check Wi-Fi and Local Network access, then tap Play.")
        case .stillConnected: return deckText("尚未确认 VPN 已断开。请在「设置 › JIT 与 VPN」或系统设置中检查连接。",
                "Couldn’t confirm that the VPN disconnected. Check Settings › JIT & VPN or iOS Settings.")
        case .interrupted: return deckText("本地连接已中断。请检查系统 VPN 设置后重试。", "The local connection was interrupted. Check your VPN in Settings and try again.")
        case .configuration: return deckText("未能启用 GLaDiOS JIT。请允许添加 VPN 配置，并确认应用签名包含网络扩展权限。",
                "Couldn’t enable GLaDiOS JIT. Allow the VPN configuration and check that the app was signed with the Network Extension entitlement.")
        case .duplicate: return deckText("发现多个 GLaDiOS JIT 配置。请在系统 VPN 设置中保留一个，其他 VPN 无需改动。",
                "Multiple GLaDiOS JIT configurations found. Keep just one in iOS VPN settings. Leave other VPNs unchanged.")
        case .foreground: return deckText("请返回 GLaDiOS 后重新开始游戏。", "Return to GLaDiOS and start the game again.")
        case .cellular: return deckText("请先连接 Wi-Fi 再启动 JIT。GLaDiOS 不会替你关闭蜂窝数据。", "Connect to Wi-Fi before enabling JIT. GLaDiOS won’t turn off cellular data.")
        }
    }
}

/// The host's transaction spans transport setup, JIT attachment and pool
/// allocation. Only the launch worker can cross the detach/Steam barrier.
@MainActor final class DeckJITNetwork: ObservableObject {
    static let shared = DeckJITNetwork()
    private static let setting = "iDeck.JIT.automatic.v1"
    private static let pending = "iDeck.JIT.external.deadline"
    private static let diagnostics = Bundle.main.object(forInfoDictionaryKey: "IDeckJITDiagnostics") as? Bool == true
    private let tunnel = DeckTunnel()
    private let hasTunnel = DeckTunnel.available
    private static let wireGuardSetting = DeckVPNPlan.automaticKey
    @Published private var allowWireGuard = UserDefaults.standard.bool(forKey:wireGuardSetting)
    @Published private var allowDefault: Bool
    private var pinnedWireGuard: Bool?
    @Published private(set) var thirdParty: Bool
    private var verifiedRoute: DeckVPNPlan.ReflectedRoute?
    private var routeRevision = 0
    private var attachedViaThirdParty = false
    var embedded: Bool { !thirdParty && hasTunnel && !usesWireGuard }
    var automatic: Bool { !thirdParty && (usesWireGuard ? allowWireGuard : allowDefault) }
    @Published private(set) var configured = false
    @Published private(set) var connected = false
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var notice: String?
    @Published private(set) var conflict = false
    enum Phase {
        case idle, saving, starting, testing, attaching, mapping, stopping
        var title: String {
            switch self {
            case .idle: ""
            case .saving: deckText("等待允许添加 VPN 配置", "Waiting for VPN permission…")
            case .starting: deckText("正在连接本机", "Connecting locally…")
            case .testing: deckText("正在验证本机环回", "Verifying local loopback…")
            case .attaching: deckText("正在开启 JIT", "Enabling JIT…")
            case .mapping: deckText("正在准备游戏代码区", "Preparing game code space…")
            case .stopping: deckText("正在断开 VPN", "Disconnecting VPN…")
            }
        }
    }
    private var lease = false
    private var manualAttachment = false
    private var booted = false
    static func bootIfNeeded() {
        // No framework loading, file logging or route discovery on ordinary cold starts.
        if diagnostics || UserDefaults.standard.double(forKey:pending) > Date().timeIntervalSince1970 {
            shared.boot()
        }
    }
    private var callback = false
    private var leftApp = false
    private var exchangeActive = false
    private var finishers: [(Bool) -> Void] = []
    private var generation = 0
    var busy: Bool { phase != .idle }
    private var shortcutFailed = false
    var available: Bool { thirdParty || embedded || usesWireGuard || LocalDevVPN.isInstalled }
    var usesWireGuard: Bool { pinnedWireGuard ?? WireGuardLoopback.shared.enabled }
    private var selectedRoute: DeckVPNPlan.Route {
        if usesWireGuard, let route = LoopbackProbe.route() {
            guard route.isVPN else { return route.interface == "?" ? .unknown : .direct }
            return route.address == "10.7.0.10" ? .local : .otherVPN
        }
        return Self.route
    }
    var managesBuiltIn: Bool {
        // The coordinator must verify third-party routes even with automation off.
        if thirdParty { return true }
        return DeckVPNPlan.managesPlay(enabled:automatic, installed:available,
            builtIn:true, paired:JITPairingFileStore.isImported, wireGuard:usesWireGuard,
            inContainer:getenv("LC_HOME_PATH") != nil, shortcuts:allowWireGuard)
    }
    var managesPlay: Bool {
        JITCoordinator.shared.resolvedMethod == .builtIn && managesBuiltIn
    }
    private init() {
        let standard = UserDefaults.standard
        thirdParty = standard.bool(forKey:DeckVPNPlan.thirdPartyKey) && !WireGuardLoopback.shared.enabled
        allowDefault = standard.object(forKey: Self.setting) as? Bool ??
            (Bundle.main.object(forInfoDictionaryKey: "IDeckAutoJITDefault") as? Bool == true)
    }

    static var route: DeckVPNPlan.Route {
        guard let raw = LoopbackProbe.route() else { return .unknown }
        return .classify(isVPN:raw.isVPN, address:raw.address, identified:raw.interface != "?")
    }
    static func assertUnoccupied() throws {
        guard route != .otherVPN, route != .local else { throw DeckVPNError.conflict }
    }
    static func probe() async -> Bool {
        await withCheckedContinuation { result in
            LoopbackProbe.check(timeout: 0.35) { probe in result.resume(returning: probe.reachable) }
        }
    }
    /// Bounded local diagnostics. Only transition names and numeric error
    /// codes, never pairing records, addresses, credentials or game names.
    static func record(_ event: String) {
        LogStore.shared.log("[ideck-jit] " + event)
        guard diagnostics else { return }
        guard let file = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask).first?
            .appendingPathComponent("iDeckJIT.log") else { return }
        let line = "\(Int(Date().timeIntervalSince1970 * 1000)) \(event)\n"
        let old = (try? Data(contentsOf:file)) ?? Data()
        let data = old.count > 8192 ? Data(old.suffix(4096).drop(while: { $0 != 10 })) : old
        try? (data + Data(line.utf8)).write(to:file,options:.atomic)
    }

    func setAutomatic(_ value: Bool) {
        guard !busy, !thirdParty else { return }
        if usesWireGuard {
            DeckVPNPlan.rememberShortcutLanguage()
            allowWireGuard = value
        }
        else { allowDefault = value }
        UserDefaults.standard.set(value,forKey:usesWireGuard ? Self.wireGuardSetting : Self.setting)
        notice = nil
        Self.record(value ? "automatic.on" : "automatic.off")
    }

    func setThirdParty(_ value: Bool) {
        guard value != thirdParty, !busy, !lease, !JITCoordinator.shared.busy,
              !value || !usesWireGuard else { return }
        generation += 1
        thirdParty = value
        UserDefaults.standard.set(value, forKey:DeckVPNPlan.thirdPartyKey)
        verifiedRoute = nil
        manualAttachment = false
        notice = nil
        refresh()
    }

    // Tests and actual JIT requests both require a fresh round trip. Never
    // cache permission to use a tunnel, even when iOS reuses an interface.
    private func verifyThirdParty() async throws {
        let revision = routeRevision
        verifiedRoute = nil
        connected = false
        let route = try await Task.detached(priority:.userInitiated) {
            try DeckVPNPlan.ReflectedRoute.check()
        }.value
        guard revision == routeRevision, thirdParty, phase == .testing,
              route == DeckVPNPlan.ReflectedRoute.current() else {
            throw DeckVPNPlan.ReflectedRoute.Failure.changed
        }
        verifiedRoute = route
        update()
        guard connected else { throw DeckVPNPlan.ReflectedRoute.Failure.changed }
        Self.record("loopback.verified")
    }

    func testThirdParty() {
        guard thirdParty, !busy, !lease, !JITCoordinator.shared.busy else { return }
        notice = nil
        phase = .testing
        Task {
            defer { phase = .idle }
            do { try await verifyThirdParty() }
            catch { report(error) }
        }
    }

    func boot() {
        guard !booted, !thirdParty else { return }
        booted = true
        Self.record(embedded ? "boot.native" : "boot.standard")
        if embedded {
            // Most launches do no preferences I/O with the VPN manager.
            // A previous process can leave a live tunnel only within its lease.
            let deadline = UserDefaults.standard.double(forKey: Self.pending)
            guard deadline > Date().timeIntervalSince1970 else { return }
            // Only the fixed-lifetime, independently owned GLaDiOS profile
            // may be reclaimed here. Never start a tunnel on application open.
            Task {
                do {
                    try await tunnel.load()
                    guard !busy, embedded else { return }
                    configured = tunnel.manager != nil
                    update()
                    if tunnel.link.active && !StikJITHelper.ready && automatic {
                        Self.record("recover.native")
                        manual(false)
                    } else if !tunnel.link.active {
                        UserDefaults.standard.removeObject(forKey:Self.pending)
                    }
                } catch { Self.record("config.read.failed") }
            }
        } else {
            let deadline = UserDefaults.standard.double(forKey:Self.pending)
            guard deadline > Date().timeIntervalSince1970 else { return }
            update()
            if deadline > Date().timeIntervalSince1970, connected, automatic {
                Self.record("recover.external")
                manual(false)
            } else { UserDefaults.standard.removeObject(forKey:Self.pending) }
        }
    }

    private func update() {
        if thirdParty {
            configured = true
            conflict = false
            if verifiedRoute != DeckVPNPlan.ReflectedRoute.current() { verifiedRoute = nil }
            connected = verifiedRoute != nil
            return
        }
        let route = selectedRoute
        if embedded {
            configured = tunnel.manager != nil
            connected = tunnel.link.active
        } else {
            connected = route == .local
            configured = available
        }
        conflict = route == .otherVPN || (embedded && route == .local && !connected)
        if !connected { manualAttachment = false }
    }
    func refresh() {
        guard !busy else { return }
        update()
        guard embedded else { return }
        let ticket = generation
        Task {
            do {
                try await tunnel.load()
                if ticket == generation && !busy { update() }
            } catch {
                if ticket == generation && !busy { report(error) }
            }
        }
    }
    func enteredBackground() {
        if thirdParty { changed() }
        if exchangeActive { leftApp = true }
    }
    func active() {
        if exchangeActive, leftApp { callback = true }
    }
    func changed() {
        if thirdParty {
            routeRevision += 1
            verifiedRoute = nil
            connected = false
        }
        if !busy { update() }
    }
    func handle(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == DeckVPNPlan.callback else { return false }
        // No unsolicited URL can start a tunnel, run a game or authorize JIT.
        if exchangeActive && usesWireGuard {
            if url.host == "done" { callback = true }
            if url.host == "failed" || url.host == "cancel" { shortcutFailed = true }
        } else if exchangeActive && DeckVPNPlan.isReturn(url) { callback = true }
        return true
    }

    private func external(_ action: DeckVPNPlan.Action) async throws {
        guard available else { throw DeckVPNError.unavailable }
        shortcutFailed = false
        let now = { ProcessInfo.processInfo.systemUptime }
        var exchange = DeckVPNPlan.Exchange(action, now:now())
        defer { callback = false; exchangeActive = false; leftApp = false }
        while true {
            let active = UIApplication.shared.applicationState == .active
            if shortcutFailed { throw DeckVPNError.shortcuts }
            let route = selectedRoute
            let reachable = (action == .connect && active && route == .local) ? await Self.probe() : false
            switch exchange.next(now:now(),active:active,returned:callback,route:route,reachable:reachable) {
            case .verified: return
            case .conflict: throw DeckVPNError.conflict
            case .timedOut: throw action == .connect ? DeckVPNError.unreachable : DeckVPNError.stillConnected
            case .open:
                guard UIApplication.shared.applicationState == .active else { throw DeckVPNError.foreground }
                callback = false
                leftApp = false
                exchangeActive = true
                Self.record("external." + action.rawValue)
                let url = usesWireGuard ? action.shortcutURL() : action.url
                guard await UIApplication.shared.open(url) else {
                    throw usesWireGuard ? DeckVPNError.shortcuts : DeckVPNError.unavailable
                }
            case .wait: break
            }
            try await Task.sleep(for:.milliseconds(125))
        }
    }

    private func enableLink() async throws {
        if thirdParty { return try await verifyThirdParty() }
        guard !JITNetworkShortcut.shared.cellularOnly else { throw DeckVPNError.cellular }
        if embedded {
            if lease { UserDefaults.standard.set(Date().timeIntervalSince1970 + DeckLoopback.lifetime + 20, forKey:Self.pending) }
            try await tunnel.connect()
        }
        else {
            guard selectedRoute != .otherVPN else { throw DeckVPNError.conflict }
            if usesWireGuard { _ = WireGuardLoopback.shared.ensure() }
            if lease { UserDefaults.standard.set(Date().timeIntervalSince1970 + 300, forKey:Self.pending) }
            try await external(.connect)
        }
        update()
        Self.record("loopback.verified")
    }

    private func disableLink() async throws {
        if embedded { try await tunnel.disconnect() }
        else {
            if selectedRoute == .local { try await external(.disconnect) }
        }
        UserDefaults.standard.removeObject(forKey:Self.pending)
        update()
        Self.record("link.down")
    }

    private func report(_ error: Error) {
        let ns = error as NSError
        let value = (error as? DeckVPNPlan.ReflectedRoute.Failure)?.errorDescription ??
            (error as? DeckVPNError)?.errorDescription ??
            (ns.domain == NEVPNErrorDomain ? DeckVPNError.configuration.errorDescription : DeckVPNError.interrupted.errorDescription)
        notice = value
        Self.record("error.\(ns.code)")
    }

    func install() {
        guard embedded && !busy else { return }
        phase = .saving
        generation += 1
        notice = nil
        Task {
            do { try await tunnel.prepare() }
            catch { report(error) }
            update()
            phase = .idle
        }
    }

    func manual(_ on: Bool, then ready: (() -> Void)? = nil) {
        guard !busy, !lease, !thirdParty else { return }
        phase = on ? .starting : .stopping
        generation += 1
        notice = nil
        Task {
            do {
                if on { try await enableLink() }
                else { try await disableLink() }
            } catch {
                if on && embedded && tunnel.link.active { try? await tunnel.disconnect() }
                report(error)
            }
            update()
            phase = .idle
            if notice == nil && connected == on { ready?() }
        }
    }

    /// Connection ownership begins before contacting the device. For an
    /// explicit attach, the user can still launch, or disconnect from the UI.
    enum Purpose: String { case play, manual, check }
    func prepare(_ purpose: Purpose = .play, then ready: @escaping () -> Void, stopped: @escaping (String) -> Void) {
        guard !busy, !lease else { stopped(DeckVPNError.busy.localizedDescription); return }
        notice = nil
        generation += 1
        let ticket = generation
        phase = thirdParty ? .testing : .starting
        pinnedWireGuard = usesWireGuard
        lease = true
        Self.record(purpose.rawValue + ".begin")
        Task {
            guard ticket == generation else { stopped(DeckVPNError.interrupted.localizedDescription); return }
            do {
                try await enableLink()
                guard ticket == generation else { stopped(DeckVPNError.interrupted.localizedDescription); return }
                guard UIApplication.shared.applicationState == .active else { throw DeckVPNError.foreground }
                phase = .attaching
                ready()
            } catch {
                guard ticket == generation else { stopped(DeckVPNError.interrupted.localizedDescription); return }
                report(error)
                let message = notice ?? DeckVPNError.interrupted.localizedDescription
                finish(reason:"connect.failed") { _ in stopped(message) }
            }
        }
    }
    func attached(forPlay: Bool) {
        guard lease, phase == .attaching else { return }
        attachedViaThirdParty = thirdParty
        Self.record("jit.attached")
        if forPlay { phase = .mapping; return }
        // The debugger still needs the device link until the first pool is
        // mapped. Do not keep phase=busy here, as that would block Play.
        lease = false
        manualAttachment = !thirdParty
        pinnedWireGuard = nil
        update()
        phase = .idle
        Self.record("manual.ready")
    }
    /// A manual JIT attach may have occurred before Play. Reuse a confirmed
    /// link and release it only at the same post-allocation boundary.
    func adoptIfNeeded() {
        guard !thirdParty, !attachedViaThirdParty, !lease, !busy,
              (managesPlay || (manualAttachment && automatic)), selectedRoute == .local else { return }
        if embedded && !tunnel.link.active { return }
        generation += 1
        pinnedWireGuard = usesWireGuard
        lease = true
        phase = .mapping
        manualAttachment = false
        Self.record("jit.adopted")
    }

    func finish(reason: String, completion: @escaping (Bool) -> Void = { _ in }) {
        guard lease else { completion(true); return }
        if thirdParty {
            // Only end our JIT transaction. The VPN belongs to the user.
            generation += 1
            routeRevision += 1
            lease = false
            pinnedWireGuard = nil
            phase = .idle
            Self.record(reason)
            completion(true)
            return
        }
        finishers.append(completion)
        guard phase != .stopping else { return }
        phase = .stopping
        Self.record(reason)
        Task {
            var ok = true
            do { try await disableLink() }
            catch {
                report(error)
                ok = false
            }
            update()
            lease = false
            pinnedWireGuard = nil
            phase = .idle
            let pending = finishers
            finishers.removeAll()
            pending.forEach { $0(ok) }
        }
    }

    /// Prepared on the Wine startup worker while the UI remains responsive.
    /// Wait for disconnection before starting any Windows/Steam process.
    nonisolated static func afterDetach() -> Bool {
        precondition(!Thread.isMainThread)
        let box = LaunchResult()
        DispatchQueue.main.async {
            shared.finish(reason:"pool.detached") { ok in
                box.ok = ok
                box.done.signal()
            }
        }
        guard box.done.wait(timeout:.now()+20) == .success else { return false }
        return box.ok
    }
    private final class LaunchResult: @unchecked Sendable {
        let done = DispatchSemaphore(value:0)
        var ok = false // Written once, read only after the semaphore signals.
    }
}
#endif
