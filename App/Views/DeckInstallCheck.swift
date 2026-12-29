// SPDX-License-Identifier: GPL-3.0-only
#if !IDECK_PREVIEW
import SwiftUI

/// User-initiated checks work without launching a process from the PC.
struct DeckInstallCheck: View {
    @State private var report: [String: Any]?
    @State private var copyFeedback = DeckInstallSummary.Feedback.ready
    @State private var testingIcon = false
    @State private var notificationStatus: String?

    private func row(_ label: String, _ value: String, warning: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(verbatim: label).foregroundStyle(BCDStyle.textSoft)
            Spacer(minLength: 0)
            Text(verbatim: value).foregroundStyle(warning ? BCDStyle.amber : Color.primary)
                .multilineTextAlignment(.trailing).monospacedDigit()
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    // A controller may retain this action across checks. Read the current
    // state on invocation instead of capturing a particular receipt.
    private func copySummary() {
        copyFeedback = DeckInstallSummary.copy(report) { text in
            let board = UIPasteboard.general
            let previous = board.changeCount
            board.setObjects([text as NSString], localOnly: true, expirationDate: nil)
            return board.changeCount != previous
        }
        AccessibilityNotification.Announcement(copyFeedback.note).post()
    }

    var body: some View {
        BCDSettingsGroup {
            BCDSettingsActionRow(id: BCDSettingsID.control(.about, "installation"),
                                 title: deckText("安装自检", "Installation Check"), note: deckText("检查扩展、内存授权和屏幕适配，完成后可测试通知图标。结果仅保存在本机。",
                                         "Check extensions, memory access and display settings. You can also test the notification icon. Results stay on this device."),
                                 symbol: "checkmark.shield") {
                copyFeedback = .ready
                report = DeckDeviceReport.checkInstallation()
            }
        }
        if let report {
            let jit = report["jitHelper"] as? Bool == true
            let memory = report["memoryHost"] as? Bool == true
            let embedded = report["transport"] as? String == "embedded"
            let tunnel = report["packetTunnel"] as? Bool == true
            VStack(alignment: .leading, spacing: 10) {
                row(deckText("构建号", "Build ID"), report["build"] as? String ?? deckText("未知", "Unknown"))
                row(deckText("JIT 助手", "JIT Helper"), jit ? deckText("已安装", "Installed") : deckText("未检测到", "Not Detected"), warning: !jit)
                row(deckText("内存助手", "Memory Helper"), memory ? deckText("已安装", "Installed") : deckText("未检测到", "Not Detected"), warning: !memory)
                row(deckText("VPN 通道", "VPN Connection"), embedded != tunnel ? deckText("扩展配置不一致", "Extension Configuration Mismatch") : (embedded ? deckText("内置", "Built-In") : deckText("外置或手动", "External or Manual")),
                    warning: embedded != tunnel)
                let increased = report["memoryLimit"] as? Bool == true
                if increased {
                    row(deckText("提高内存上限", "Increased Memory Limit"), deckText("已授权", "Granted"))
                } else {
                    DeckMemorySettingsAction(section: .about)
                }
                if let limit = report["processLimitMiB"] as? Int {
                    row(deckText("当前应用内存上限（估算）", "Estimated App Memory Limit"), "\(limit) MiB")
                }
                row(deckText("扩展虚拟地址", "Extended Virtual Addressing"), report["extendedVA"] as? Bool == true ? deckText("已授权", "Granted") : deckText("未授权", "Not Granted"))
                Divider()
                row(deckText("屏幕像素", "Screen Pixels"), report["panel"] as? String ?? deckText("未知", "Unknown"))
                row(deckText("新游戏推荐分辨率", "Suggested Resolution for New Games"), report["newGameDefault"] as? String ?? deckText("未知", "Unknown"))
                if let supported = report["frameGenerationFX"] as? Bool {
                    row(deckText("MetalFX 帧生成", "MetalFX Frame Generation"), supported ? deckText("设备支持", "Supported") : deckText("设备不支持", "Unsupported"))
                }
                if !jit || !memory || embedded != tunnel {
                    Text(deckText("请保留现有数据，使用原签名身份重新安装并保留所需扩展。",
                            "Reinstall over the existing app using the original signing identity. Keep your data and the required extensions."))
                        .font(.footnote).foregroundStyle(BCDStyle.amber)
                }
                Text(verbatim: report["written"] as? Bool == true
                     ? deckText("已生成本次自检结果。安装状态不代表 JIT 已开启。", "Check complete. Installation status doesn’t indicate whether JIT is active.")
                     : deckText("结果未能写入本机缓存，电脑暂时无法读取。", "Couldn’t cache the results on this device. Your computer can’t read them yet."))
                    .font(.footnote).foregroundStyle(BCDStyle.textSoft)
            }
            .bcdCard(padding: 16)
            BCDSettingsGroup {
                BCDSettingsActionRow(id: BCDSettingsID.control(.about, "copyInstallation"),
                                     title: DeckInstallSummary.title, note: copyFeedback.note,
                                     symbol: "doc.on.doc", action: copySummary)
                    .task(id: copyFeedback) {
                        guard copyFeedback != .ready else { return }
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled { copyFeedback = .ready }
                    }
                    .onDisappear { copyFeedback = .ready }
                BCDSettingsActionRow(id: BCDSettingsID.control(.about, "notificationIcon"),
                                     title: deckText("测试通知图标", "Test Notification Icon"),
                                     note: notificationStatus ?? deckText("使用已有权限，5 秒后发送一条静音通知。无需下载或启动游戏。",
                                             "Sends a silent notification in 5 seconds using existing permissions. No download or game launch required."),
                                     symbol: "bell.badge", enabled: !testingIcon) {
                    guard !testingIcon else { return }
                    testingIcon = true
                    Task { @MainActor in
                        notificationStatus = await DeckNotificationCheck.schedule()
                        testingIcon = false
                    }
                }
            }
            HStack(alignment: .top, spacing: 10) {
                DeckMark().frame(width: 36, height: 36)
                Text(deckText("若主屏幕已显示橙眼，通知仍是旧图标，请在游戏和下载结束后重启设备，再发一条测试通知。无需卸载。",
                        "If the Home Screen shows the orange eye but notifications still show the old icon, finish playing and downloading, restart the device, then send another test. You can keep the app installed."))
                    .font(.footnote).foregroundStyle(BCDStyle.textSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
#endif
