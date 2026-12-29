// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

extension DeckMemoryAccess {
    #if !IDECK_PREVIEW
    private static let embeddedGrant = profileGrant(DeviceDiagnostics.embeddedProfile())
    #endif

    @MainActor static func current() -> Self {
        #if IDECK_PREVIEW
        let fixture = UserDefaults.standard.string(forKey: "DeckMemoryProfile")
        return Self(granted: fixture == nil || fixture == "granted",
                    profileAllows: fixture == "unknown" ? nil : fixture != "missing",
                    limitBytes: fixture == nil || fixture == "granted" ? 6_379_000_000 : 4 << 30, physicalBytes: 8 << 30)
        #else
        let status = BCDMemoryLive.measure()
        let hint = status.increasedLimit ? nil : embeddedGrant
        return Self(granted: status.increasedLimit, profileAllows: hint,
                    limitBytes: status.limitBytes, physicalBytes: status.deviceBytes)
        #endif
    }

    var explanation: String {
        switch status {
        case .granted:
            deckText("当前签名已包含提高内存上限的权限。实际可用内存还取决于机型和系统状态。",
                    "The app is signed with Increased Memory Limit. Available memory also depends on the device and system conditions.")
        case .missingSignature:
            deckText("描述文件已允许提高上限，但当前签名没有保留这项权限。请让原签名工具为 GLaDiOS 主程序保留它。",
                    "Your provisioning profile allows Increased Memory Limit, but the signature omitted it. Use your original signing tool to keep the entitlement on the main GLaDiOS app.")
        case .missingProfileGrant:
            deckText("当前描述文件没有这项权限。请用原签名工具为 GLaDiOS 主程序申请权限并更新描述文件。",
                    "The current profile lacks this entitlement. Use the original signing tool to request it for the main GLaDiOS app and update the profile.")
        case .unknownProfile:
            deckText("无法核对描述文件。请用原签名工具检查主程序的描述文件和最终签名，两处都要包含这项权限。",
                    "Couldn’t verify the provisioning profile. Check both the main app’s profile and the final signature in your original signing tool. Both must include the entitlement.")
        }
    }

    // The prompt may leave the device only when the user copies or shares it.
    // No app identifier, team, device, profile, log or game information.
    var repairPrompt: String {
        deckText("""
        请按 https://www.gladios.org/AGENTS.md 修复本机 GLaDiOS 的「提高内存上限」权限。\(explanation)
        先只读核对设备、版本和原签名，已授权只需验收。同版工具支持时用 auto --repair-memory。沿用原版本、签名工具、账号、团队、应用标识和钥匙串组，保留数据、配对、两个助手和已有权限，不要卸载或降权。
        优先复用已有授权。需向 Apple 申请或覆盖安装时，先说明影响、确认游戏已退出和备份可用，并征得我同意。只为主程序申请 Increased Memory Limit。登录和系统授权由我完成。装完回读确认 memoryLimit=true 和两个助手都在。
        """, """
        Follow https://www.gladios.org/AGENTS.md to repair the Increased Memory Limit entitlement for GLaDiOS on this device. \(explanation)
        First, check the device, version and original signature without making changes. If the entitlement is already granted, just verify the installation. Use auto --repair-memory if the matching tool supports it. Keep the original version, tool, account, team, app ID, keychain groups, data, pairing, both helpers and all existing entitlements. Do not uninstall or reduce privileges.
        Reuse existing authorization when possible. Before requesting anything from Apple or installing over the app, explain the impact, confirm that games are closed and backups are available, and ask for my approval. Request Increased Memory Limit only for the main app. I’ll handle sign-in and system prompts. After installation, verify memoryLimit=true and both helpers on the device.
        """)
    }
}

/// Reuse the same diagnosis and controller navigation from the library,
/// Settings, installation check and an affected game's details.
struct DeckMemoryGuide: View {
    static let prefix = "ideck.memory."
    @Environment(\.scenePhase) private var phase
    @State private var access = DeckMemoryAccess.current()
    @State private var route: Route?
    @State private var copied = false
    @State private var checked = false

    private enum Route: String, CaseIterable {
        case mac, windows, phone

        var title: String {
            switch self {
            case .mac: deckText("用 Mac 和 Xcode 签名", "Sign with Xcode on Mac")
            case .windows: deckText("用 Windows 签名", "Sign on Windows")
            case .phone: deckText("用手机上的签名工具", "Use a Signing App on Your Device")
            }
        }

        var steps: [String] {
            switch self {
            case .mac: [
                deckText("用数据线连接设备。在 Xcode 的 Settings › Apple Accounts 登录原账号。普通账号选择原来的 Personal Team。",
                        "Connect the device by cable. In Xcode, sign in with the original account under Settings › Apple Accounts. For a free account, select the original Personal Team."),
                deckText("用上方指令让电脑处理。自行构建时，选主程序的 Signing & Capabilities › + Capability，添加 Increased Memory Limit，开启自动签名。",
                        "Use the instructions above on your computer. If building yourself, open Signing & Capabilities › + Capability for the main app, add Increased Memory Limit and enable automatic signing."),
                deckText("核对原团队和应用标识，按提示批准签名。保留 JIT 助手和内存助手，覆盖安装后重新打开 GLaDiOS。",
                        "Check the original team and app ID, then approve signing when prompted. Keep the JIT and memory helpers. Reopen GLaDiOS after installing over the existing copy.")
            ]
            case .windows: [
                deckText("连接设备，用上方指令检查本机开发证书和描述文件。已有匹配授权时，电脑可直接重签。",
                        "Connect the device and use the instructions above to check local development certificates and profiles. Your computer can re-sign the app if a matching authorization is available."),
                deckText("缺少授权时，用同版 Windows 包的离线助手准备待签 IPA，再在原签名工具中为主程序启用 Increased Memory Limit。离线助手不能签发权限。",
                        "If authorization is missing, use the offline assistant from the matching Windows kit to prepare the IPA. Enable Increased Memory Limit for the main app in your original signing tool. The offline assistant can’t grant entitlements."),
                deckText("确认是原账号、原应用标识并保留两个助手，再覆盖安装。若工具会删除权限或扩展，请停下并保留原安装。",
                        "Check that the original account, app ID and both helpers are kept, then install over the app. If the tool would remove entitlements or extensions, stop and keep the existing installation.")
            ]
            case .phone: [
                deckText("打开最初安装 GLaDiOS 的签名工具，检查是否支持 Increased Memory Limit。请继续使用原账号和应用标识。",
                        "Open the tool you originally used to install GLaDiOS. Check whether it supports Increased Memory Limit. Keep your original account and app ID."),
                deckText("例如，原来使用 AltStore Classic 的用户可用 2.2 或更新版本，在 My Apps 点「+」选择同版 GLaDiOS IPA，保留两个扩展并完成签名。",
                        "If you used AltStore Classic, use version 2.2 or later. Tap + in My Apps, select the same version of the GLaDiOS IPA, keep both extensions and finish signing."),
                deckText("如果它提示要卸载、改标识或移除扩展，请取消。工具不支持时，用上方指令在电脑上检查可用的签名方式。",
                        "Cancel if asked to uninstall, change the app ID or remove extensions. If the tool lacks support, use the instructions above to check signing options on your computer.")
            ]
            }
        }
    }

    var body: some View {
        ScrollViewReader { reader in
            guide.onChange(of: route) { _, selection in
                if let selection {
                    reader.scrollTo(Self.prefix + selection.rawValue, anchor: .top)
                }
            }
        }
    }

    private var guide: some View {
        DeckMenuSheet(title: deckText("提高内存上限", "Increased Memory Limit"), prefix: Self.prefix,
                      order: access.granted ? ["check"] : ["copy"] + Route.allCases.map(\.rawValue) + ["check"],
                      done: access.granted ? deckText("完成", "Done") : deckText("稍后", "Later")) {
            diagnosis
            if !access.granted {
                handoff
                DeckSheetGroup(title: deckText("按原签名方式查看步骤", "Steps for Your Signing Method")) {
                    ForEach(Route.allCases, id: \.self) { item in
                        routeRow(item)
                    }
                }
            }
            DeckSheetGroup {
                Button(action: recheck) {
                    Label(checked && !access.granted ? deckText("仍未授权 · 再次检查", "Still Not Granted · Check Again") : deckText("重新检查授权", "Check Again"), systemImage: "arrow.clockwise")
                }.deckFocus(Self.prefix + "check", action: recheck)
            }
            Text(verbatim: footer)
                .font(.footnote).foregroundStyle(DeckInk.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onChange(of: phase) { _, value in
            if value == .active { access = .current() }
        }
    }

    private var diagnosis: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(access.granted ? deckText("主程序已授权", "Granted to Main App") : deckText("正在使用系统默认上限", "Using the System Memory Limit"),
                  systemImage: access.granted ? "checkmark.seal.fill" : "memorychip")
                .font(.headline).foregroundStyle(access.granted ? DeckInk.success : DeckInk.warning)
            if let limit = access.limitMiB {
                Text(verbatim: deckText("当前进程上限约 \(limit) MiB", "Estimated process limit · \(limit) MiB")).font(.subheadline.monospacedDigit())
            }
            if !access.granted {
                Text(deckText("大型游戏可能提前退出。普通 Apple 账号也能申请，但需要重新签名，GLaDiOS 无法自行开通。",
                        "Large games may quit early. Free Apple accounts can request this entitlement too. It requires re-signing, and GLaDiOS can’t enable it on its own."))
            }
            Text(verbatim: access.explanation).foregroundStyle(DeckInk.muted)
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var handoff: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button(action: copy) {
                    Label(copied ? deckText("已复制修复指令", "Repair Instructions Copied") : deckText("复制电脑修复指令", "Copy Repair Instructions"),
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                        .padding(.horizontal, 8).foregroundStyle(DeckInk.onAccent)
                        .background(DeckInk.active, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(DeckPress())
                .bcdFocusable(Self.prefix + "copy", cornerRadius: 12, action: copy)
                .id(Self.prefix + "copy").accessibilityIdentifier(Self.prefix + "copy")
                ShareLink(item: access.repairPrompt) {
                    Image(systemName: "square.and.arrow.up").frame(width: 48, height: 48)
                        .background(DeckInk.inset, in: RoundedRectangle(cornerRadius: 12))
                }
                .accessibilityLabel(deckText("分享电脑修复指令", "Share Repair Instructions"))
            }
            Text(deckText("用数据线连接电脑，将指令粘贴到电脑上的编程助手。先退出游戏、备份存档，再用原账号和标识覆盖安装。请勿卸载。",
                    "Connect by cable and paste these instructions into a coding assistant on your computer. Quit games and back up saves first. Install over the app using the original account and ID. Do not uninstall."))
                .font(.footnote).foregroundStyle(DeckInk.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func routeRow(_ item: Route) -> some View {
        let expanded = route == item
        let toggle = { route = route == item ? nil : item }
        return VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                HStack {
                    Text(verbatim: item.title)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.bold()).foregroundStyle(DeckInk.muted)
                }
            }
            .accessibilityValue(expanded ? deckText("已展开", "Expanded") : deckText("已收起", "Collapsed"))
            .deckFocus(Self.prefix + item.rawValue, action: toggle)
            if expanded {
                ForEach(Array(item.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\(index + 1)").bold().foregroundStyle(DeckInk.active)
                        Text(verbatim: step).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.subheadline).padding(.horizontal, 12).padding(.bottom, 6)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var footer: String {
        if access.granted { return deckText("当前进程上限是估算值，游戏还需与 GLaDiOS 共享这部分内存。", "The process limit is an estimate. The game shares this memory with GLaDiOS.") }
        return deckText("覆盖安装后，重开 GLaDiOS 会自动检查。也可在「设置 › 支持 › 关于 GLaDiOS › 安装自检」确认「提高内存上限」显示已授权。",
                "GLaDiOS checks again when you reopen it after installation. You can also check that Increased Memory Limit shows Granted in Settings › Support › About GLaDiOS › Installation Check.")
    }

    private func copy() {
        UIPasteboard.general.string = access.repairPrompt
        copied = true
    }

    private func recheck() {
        access = .current()
        checked = true
    }
}

struct DeckMemorySettingsAction: View {
    let section: BCDSettingsSection
    @EnvironmentObject private var model: BCDSettingsModel
    @State private var presented = false

    var body: some View {
        BCDSettingsActionRow(id: BCDSettingsID.control(section, "memoryGuide"), title: deckText("提高内存上限", "Increased Memory Limit"),
                             note: deckText("查看未授权的原因和修复步骤。普通 Apple 账号也可申请。", "See why access is missing and how to fix it. Free Apple accounts can apply too."),
                             detail: deckText("未授权", "Not Granted")) {
            model.cover({ presented = false }, layer: DeckMemoryGuide.prefix)
            presented = true
        }
        .sheet(isPresented: $presented, onDismiss: { model.cover(nil) }) {
            DeckMemoryGuide()
        }
    }
}

/// Count an impression only once the sheet is actually visible. In
/// particular, a launch used just for deployment may end during onboarding.
struct DeckMemoryStartup: ViewModifier {
    let focus: BCDFocus
    let ready: Bool
    let granted: Bool
    @Environment(\.scenePhase) private var phase
    @State private var build: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: ready && phase == .active, initial: true) { _, canPresent in
                guard canPresent, build == nil else { return }
                build = DeckMemoryAccess.pendingBuild(granted: granted,
                    info: Bundle.main.infoDictionary ?? [:], defaults: .standard)
            }
            .sheet(isPresented: Binding(get: { build != nil }, set: { if !$0 { build = nil } }),
                   onDismiss: BCDPresentation.didClose) {
                DeckMemoryGuide()
                    .environmentObject(focus)
                    .onAppear {
                        if let build {
                            UserDefaults.standard.set(build, forKey: DeckMemoryAccess.shownKey)
                        }
                    }
            }
    }
}
