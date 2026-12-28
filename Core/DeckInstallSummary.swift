// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// Only the fixed labels below can reach the clipboard. Never serialize the
/// receipt, which also holds a nonce, device measurements and signing hints.
enum DeckInstallSummary {
    static var title: String { deckText("复制自检摘要", "Copy Check Summary") }

    enum Feedback {
        case ready, copied, unconfirmed, incomplete

        var note: String {
            switch self {
            case .ready:
                deckText("只复制检查结果和可识别的构建号。不含标识或日志，不会自动发送。",
                         "Copies check results and recognized build numbers. No IDs or logs. Nothing is sent.")
            case .copied:
                deckText("摘要已复制到本机剪贴板。求助时可自行粘贴。",
                         "Copied to this device’s clipboard. Paste it when asking for help.")
            case .unconfirmed:
                deckText("无法确认是否已复制。请重试。", "Couldn’t confirm the copy. Try again.")
            case .incomplete:
                deckText("自检结果不完整。请重新运行安装自检。", "Results are incomplete. Run Installation Check again.")
            }
        }
    }

    static func copy(_ report: [String: Any]?, using write: (String) -> Bool) -> Feedback {
        // checkInstallation supplies native Swift flags. Coercing NSNumber
        // values or treating missing fields as false would misreport the check.
        func flag(_ key: String) -> Bool? {
            guard let value = report?[key], type(of: value) == Bool.self else { return nil }
            return value as? Bool
        }
        guard flag("manual") == true, let cached = flag("written"),
              let jit = flag("jitHelper"), let memory = flag("memoryHost"),
              let increased = flag("memoryLimit"), let extended = flag("extendedVA"),
              let frames = flag("frameGenerationFX"), let tunnel = flag("packetTunnel") else {
            return .incomplete
        }
        let vpn: String
        switch (report?["transport"] as? String, tunnel) {
        case ("embedded", true): vpn = deckText("内置", "Built-in")
        case ("companion", false): vpn = deckText("外置或手动", "External or manual")
        case ("embedded", false), ("companion", true): vpn = deckText("扩展配置不一致", "Extension configuration mismatch")
        default: return .incomplete
        }

        // Build tags are user-chosen in local builds. Emit only a canonical
        // gladios01…gladios99 label, never the supplied string.
        var heading = deckText("GLaDiOS · 安装自检", "GLaDiOS · Installation Check")
        if let raw = report?["build"] as? String, raw.utf8.count == 9,
           let number = Int(raw.suffix(2)), (1...99).contains(number) {
            let label = number < 10 ? "gladios0\(number)" : "gladios\(number)"
            if raw == label { heading += " · " + label }
        }
        func installed(_ present: Bool) -> String {
            present ? deckText("已安装", "Installed") : deckText("未检测到", "Not detected")
        }
        func permission(_ granted: Bool) -> String {
            granted ? deckText("已授权", "Granted") : deckText("未授权", "Not granted")
        }
        var lines = [
            heading,
            deckText("JIT 助手", "JIT helper") + " · " + installed(jit),
            deckText("内存助手", "Memory helper") + " · " + installed(memory),
            deckText("VPN 通道", "VPN mode") + " · " + vpn,
            deckText("提高内存上限", "Increased memory limit") + " · " + permission(increased),
            deckText("扩展虚拟地址", "Extended virtual addressing") + " · " + permission(extended),
            deckText("MetalFX 帧生成", "MetalFX frame generation") + " · " +
                (frames ? deckText("支持", "Supported") : deckText("不支持", "Unsupported"))
        ]
        if !cached { lines.append(deckText("本机缓存写入失败。", "Couldn’t cache the results.")) }
        lines.append(deckText("未测试 JIT 或游戏运行。", "JIT and games were not tested."))
        return write(lines.joined(separator: "\n")) ? .copied : .unconfirmed
    }
}
