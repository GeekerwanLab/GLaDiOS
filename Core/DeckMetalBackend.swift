// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Policy and user-facing copy for selecting the Metal graphics backend.
/// Optimized Metal 3 is the default; Metal 4 remains strictly opt-in for development and testing.
enum DeckMetalBackend {
    static let key = "mtl4-backend"
    static let envKey = "env.MADEIRA_MTL4"
    static let enabledValue = "auto"
    static var title: String { deckText("Metal 4 图形后端（实验性）", "Metal 4 Backend (Experimental)") }
    static var warning: String { deckText("默认使用已优化的 Metal 3 后端。警告：Metal 4 后端目前仍处于初级阶段，可能出现偶发卡顿、画面异常或兼容性问题，仅供开发与测试使用，普通游玩请保持关闭。修改后需重新启动游戏生效。",
            "Optimized Metal 3 is the default. Warning! Metal 4 is in early development and may cause stutters, visual glitches or compatibility issues. Use it only for development and testing. Leave it off for normal play. Restart the game to apply changes.") }
    static var confirmTitle: String { deckText("启用实验性 Metal 4 后端？", "Enable the experimental Metal 4 backend?") }
    static var confirmMessage: String { deckText("Metal 4 后端目前仍处于初级阶段，仅供开发与测试使用，可能出现偶发卡顿或兼容性问题。普通游玩请保持关闭，继续使用已优化的 Metal 3 默认后端。",
            "Metal 4 is in early development. It may cause stutters or compatibility issues. Use it only for development and testing. For normal play, keep the default optimized Metal 3 backend.") }
    static var confirmAction: String { deckText("仍要启用（仅供开发）", "Enable Anyway (Development Only)") }

    static func isExperimentalEnabled(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "on", "true", "yes", "auto":
            return true
        default:
            return false
        }
    }

    static func configValue(forExperimentalEnabled on: Bool) -> String? {
        on ? enabledValue : nil
    }

    static func requiresConfirmation(key candidate: String, value: String?) -> Bool {
        let normalized = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized == key || normalized == envKey.lowercased() else { return false }
        return isExperimentalEnabled(value)
    }

    static func effectiveEnabled(values: [String: String]) -> Bool {
        if let env = values[envKey], !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isExperimentalEnabled(env)
        }
        return isExperimentalEnabled(values[key])
    }

    static func effectiveSummary(values: [String: String]) -> String {
        if let env = values[envKey], !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let backend = isExperimentalEnabled(env) ? deckText("Metal 4（实验性）", "Metal 4 (Experimental)") : deckText("已优化的 Metal 3", "Optimized Metal 3")
            return deckText("当前配置：\(backend)（由 \(envKey) 覆盖）", "Active backend · \(backend) (overridden by \(envKey))")
        }
        if let cfg = values[key], !cfg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let backend = isExperimentalEnabled(cfg) ? deckText("Metal 4（实验性）", "Metal 4 (Experimental)") : deckText("已优化的 Metal 3", "Optimized Metal 3")
            return deckText("当前配置：\(backend)（由 \(key) 覆盖）", "Active backend · \(backend) (overridden by \(key))")
        }
        return deckText("当前配置：已优化的 Metal 3（默认）", "Active backend · Optimized Metal 3 (default)")
    }
}
