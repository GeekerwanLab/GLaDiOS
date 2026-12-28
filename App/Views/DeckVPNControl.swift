// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import NetworkExtension

#if BCD_PREVIEW
/// Layout fixture only. Simulator cannot own a device tunnel.
@MainActor final class DeckJITNetwork: ObservableObject {
    static let shared = DeckJITNetwork()
    @Published var automatic = true
    @Published var configured = false
    @Published var connected = false
    let embedded = true, available = true, busy = false, usesWireGuard = false
    var conflict:Bool { UserDefaults.standard.bool(forKey:"DeckConflict") }
    init() {
        connected = UserDefaults.standard.bool(forKey:"DeckConnected")
        configured = UserDefaults.standard.bool(forKey:"DeckConfigured")
        automatic = !UserDefaults.standard.bool(forKey:"DeckManual")
    }
    let notice: String? = nil
    let phase = Stage.idle
    enum Stage { case idle; var title: String { "" } }
    func setAutomatic(_ on: Bool) { automatic = on }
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
                conflict:conflict,manualProvider:usesWireGuard || getenv("LC_HOME_PATH") != nil)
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
        if link.conflict { return deckText("请先断开其他 VPN。GLaDiOS 会保留原有配置。", "Disconnect the other VPN first. GLaDiOS will keep its configuration.") }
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
