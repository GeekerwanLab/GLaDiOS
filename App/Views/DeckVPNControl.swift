// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import NetworkExtension

#if BCD_PREVIEW
/// Layout fixture only. Simulator cannot own a device tunnel.
@MainActor final class DeckJITNetwork: ObservableObject {
    static let shared = DeckJITNetwork()
    @Published private var allowAutomatic = true
    @Published var thirdParty = false
    var automatic: Bool { !thirdParty && allowAutomatic }
    @Published var configured = false
    @Published var connected = false
    let embedded = true, available = true, busy = false, usesWireGuard = false
    var conflict:Bool { UserDefaults.standard.bool(forKey:"DeckConflict") }
    init() {
        connected = UserDefaults.standard.bool(forKey:"DeckConnected")
        configured = UserDefaults.standard.bool(forKey:"DeckConfigured")
        allowAutomatic = !UserDefaults.standard.bool(forKey:"DeckManual")
    }
    let notice: String? = nil
    let phase = Stage.idle
    enum Stage { case idle; var title: String { "" } }
    func setAutomatic(_ on: Bool) { allowAutomatic = on }
    func setThirdParty(_ on: Bool) { thirdParty = on; connected = false }
    func testThirdParty() { connected = false }
    func install() { configured = true }
    func manual(_ on:Bool,then ready: (() -> Void)? = nil) { connected = on; ready?() }
    func refresh() {}
    func changed() {}
}
#endif

extension DeckJITNetwork {
    func prompt(builtIn:Bool, paired:Bool, waiting:Bool) -> DeckJITPrompt {
        .action(builtIn:builtIn,paired:paired,busy:waiting || busy,
                connected:connected,automatic:automatic,available:available,
                conflict:conflict,manualProvider:usesWireGuard || getenv("LC_HOME_PATH") != nil,
                thirdParty:thirdParty)
    }
    var quickPrompt: DeckJITPrompt {
        #if BCD_PREVIEW
        prompt(builtIn:true,paired:!UserDefaults.standard.bool(forKey:"DeckUnpaired"),waiting:false)
        #else
        prompt(builtIn:JITCoordinator.shared.resolvedMethod == .builtIn,
               paired:JITPairingFileStore.isImported,waiting:false)
        #endif
    }
}

/// The user connects and disconnects this VPN in its own app. Never display
/// an automation or connection button that could operate another profile.
struct DeckThirdPartyControl: View {
    @ObservedObject private var link = DeckJITNetwork.shared
    // The settings page can move the entire connection card when a mode
    // changes. Only the new card should register the new controller action.
    let active: Bool
    let builtIn: Bool
    let wireGuard: Bool
    let blocked: Bool
    let prefix: String
    let refresh: () -> Void

    private var detail: String {
        if wireGuard {
            return deckText("请先关闭下方的 WireGuard 环回连接。", "Turn off WireGuard loopback below first.")
        }
        if !builtIn {
            return deckText("请先选择「内置」JIT 方式。", "Select the Built-in JIT method first.")
        }
        return deckText("仅用于支持将 10.7.0.1/32 送回本机的可信 VPN。请在 VPN 应用中开启环回并连接，GLaDiOS 不会切换或断开它。",
                        "Use only a trusted VPN that reflects 10.7.0.1/32 to this device. Enable loopback and connect in your VPN app. GLaDiOS won’t switch or disconnect it.")
    }

    var body: some View {
        BCDSectionKit.SwitchRow(title:deckText("第三方 VPN 环回（实验性）", "Third-party VPN loopback (Experimental)"),
            detail:detail, isOn:active, id:prefix+"thirdParty",
            enabled:!blocked && !link.busy && (active || (builtIn && !wireGuard))) {
            link.setThirdParty($0)
            refresh()
        }
        .onAppear { if link.thirdParty { link.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for:.NEVPNStatusDidChange)) { _ in
            if link.thirdParty { link.changed() }
        }
        if active {
            VStack(alignment:.leading, spacing:12) {
                if link.busy {
                    BCDSectionKit.Note(text:link.phase.title, symbol:"hourglass")
                } else if let notice = link.notice {
                    BCDSectionKit.Note(text:notice, symbol:"exclamationmark.circle", tone:.warn)
                } else if link.connected {
                    BCDSectionKit.Note(text:deckText("连接成功。请点「检查配置」验证设备，再开启 JIT。",
                        "Connected. Tap Check Setup to verify this device, then enable JIT."),
                        symbol:"checkmark.circle.fill", tone:.good)
                } else {
                    BCDSectionKit.Note(text:deckText("连接后点「测试」，确认环回和本机服务可用。",
                        "Once connected, tap Test to check loopback and the device service."), symbol:"network")
                }
                BCDSectionKit.ActionButton(title:deckText("测试", "Test"),
                    symbol:"antenna.radiowaves.left.and.right", kind:.quiet, id:prefix+"thirdParty.test",
                    enabled:builtIn && !blocked && !link.busy) { link.testThirdParty() }
            }
        }
    }
}

/// Both the launcher and advanced JIT page observe the same in-flight state.
/// The switches are laid out with the surrounding menu's controller bindings.
struct DeckVPNControl: View {
    @ObservedObject private var link = DeckJITNetwork.shared
    var blocked = false
    private var enabled: Bool { !blocked && !link.busy }
    private var allowConnect: Bool {
        enabled && link.available && (link.connected || !link.conflict)
    }
    private var installNeeded: Bool { link.embedded && !link.configured }
    private var title: String {
        if link.usesWireGuard { return "WireGuard" }
        return link.embedded ? deckText("内置 VPN", "Built-In VPN") : "LocalDevVPN"
    }
    private var status: String {
        if link.busy { return link.phase.title }
        if link.conflict { return deckText("其他 VPN 使用中", "Another VPN Is Active") }
        if !link.available { return deckText("未安装", "Not Installed") }
        if installNeeded { return deckText("待授权", "Permission Required") }
        return link.connected ? deckText("已连接", "Connected") : deckText("已断开", "Disconnected")
    }
    private var detail: String {
        if let notice = link.notice { return notice }
        if link.conflict { return deckText("若当前 VPN 支持本机环回，可在「本地连接」选择「第三方 VPN 环回」。否则请先断开其他 VPN。",
            "If your VPN supports local loopback, choose Third-party VPN Loopback under Local Connection. Otherwise, disconnect the other VPN first.") }
        if !link.available { return deckText("可使用独立 LocalDevVPN，或在 JIT 设置中选择 WireGuard。", "Use the standalone LocalDevVPN app or select WireGuard in JIT settings.") }
        if link.usesWireGuard {
            return DeckVPNPlan.shortcutGuide()
        }
        if !link.automatic { return deckText("自动管理已关闭。启动游戏前，请自行连接本机通道。", "Automatic management is off. Connect the local tunnel before starting a game.") }
        if installNeeded { return deckText("首次需允许添加「GLaDiOS JIT」。以后点「开始游戏」会自动连接，代码区就绪后断开。",
                "Allow GLaDiOS JIT to add a VPN configuration the first time. Tapping Play will then connect automatically and disconnect once code space is ready.") }
        if link.embedded { return deckText("仅在开启内置 JIT 时连接，进入游戏前断开。单独连接最多维持 2 分钟。",
                "Connects only to enable built-in JIT and disconnects before play. A standalone connection lasts up to 2 minutes.") }
        return deckText("启动内建 JIT 时会短暂打开 LocalDevVPN，连接和断开后自动返回。",
                "Enabling built-in JIT briefly opens LocalDevVPN. You’ll return automatically after connecting or disconnecting.")
    }
    private var buttonTitle: String {
        if installNeeded { return deckText("添加 VPN 配置", "Add VPN Configuration") }
        return link.connected ? deckText("断开", "Disconnect") : deckText("连接", "Connect")
    }
    private var buttonIcon: String { installNeeded ? "plus.circle" : (link.connected ? "link.badge.minus" : "link") }
    private func change() {
        guard allowConnect else { return }
        if installNeeded { link.install() }
        else { link.manual(!link.connected) }
    }
    var body: some View {
        BCDSectionKit.Card(eyebrow:deckText("启动游戏", "Start Game"),symbol:"bolt.shield",accent:installNeeded) {
            BCDSectionKit.SwitchRow(title:deckText("自动管理 VPN", "Manage VPN Automatically"),detail:detail,
                isOn:link.automatic,id:"settings.jit.autoVPN",enabled:enabled && link.available) {
                link.setAutomatic($0)
            }
            BCDSectionKit.Note(text:title+" · "+status, symbol:"network",
                tone:link.conflict || link.notice != nil ? .warn : (link.connected ? .good : .info))
            if link.available {
                BCDSectionKit.ActionButton(title:buttonTitle, symbol:buttonIcon, kind:installNeeded ? .primary : .outline,
                    fill:true, id:"settings.jit.manageVPN",enabled:allowConnect,action:change)
            }
            if link.automatic && link.available {
                Text(deckText("从这里或「快速访问」开启 JIT 也会自动连接。手动开启后请尽快开始游戏，代码区准备好后会自动断开。",
                        "Enabling JIT here or in Quick Access also connects automatically. After enabling it manually, start the game soon. The VPN disconnects once code space is ready."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            if link.embedded {
                Text(deckText("只连接本机。基于 LocalDevVPN，由 Stossy11 和贡献者开发。", "Connects only to this device. Based on LocalDevVPN by Stossy11 and contributors."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }.onAppear { link.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:.NEVPNStatusDidChange)) { _ in link.changed() }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in link.refresh() }
    }
}
