// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

/// A snapshot of this game's saves. Steam reports files, Epic reports parts of a snapshot.
/// Keep the numeric values until display so a language change also updates an active transfer.
struct DeckCloudStatus: Equatable {
    let state: BCDCloudSaves
    let names: BCDCloudNames

    init?(_ cloud: BCDCloudSaves?, names: BCDCloudNames = .init(), problem: String? = nil) {
        guard let cloud else { return nil }
        switch cloud {
        case .off, .unsupported, .signedOut: return nil
        case .synced, .waiting:
            // A Steam transfer may fail after some saves arrived. The comparison
            // that follows can be ready even though the transfer did not finish.
            state = problem.map(BCDCloudSaves.failed) ?? cloud
        default: state = cloud
        }
        self.names = names
    }

    var title: String {
        deckText(names.front == .epic ? "Epic 云存档" : "Steam 云存档", names.cloud)
    }

    var hasSaves: Bool {
        switch state {
        case .synced(let count), .waiting(let count): count > 0
        default: false
        }
    }

    var working: Bool {
        switch state {
        case .checking, .moving: true
        default: false
        }
    }

    var fraction: Double? {
        guard case let .moving(_, done, total) = state, total > 0 else { return nil }
        return Double(min(total, max(0, done))) / Double(total)
    }

    var symbol: String {
        switch state {
        case .moving(let up, _, _): up ? "icloud.and.arrow.up" : "icloud.and.arrow.down"
        case .synced(let count) where count > 0: "checkmark.icloud"
        case .differ, .failed: "exclamationmark.icloud"
        default: "icloud"
        }
    }

    var detail: String {
        switch state {
        case .checking: return deckText("正在检查…", "Checking…")
        case .moving(let up, let done, let total):
            let action = up ? deckText("正在上传", "Uploading") : deckText("正在下载", "Downloading")
            guard let fraction else { return action + "…" }
            let percent = fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down).locale(DeckLanguage.current.locale))
            if names.front == .epic { return "\(action) · \(percent)" }
            return "\(action) · \(min(total, max(0, done)))/\(total) · \(percent)"
        case .synced(let count): return count > 0 ? deckText("已同步", "Up to date") : deckText("暂无存档", "No saves yet")
        case .waiting(let count): return deckText("\(count) 份待同步", "Pending sync · \(count)")
        case .differ(let count):
            return count == 1 ? deckText("1 份存档冲突，选择版本", "1 conflict · Choose saves")
                : deckText("\(count) 份存档冲突，选择版本", "\(count) conflicts · Choose saves")
        case .failed: return deckText("同步失败，查看详情", "Sync failed · View details")
        case .notChecked: return deckText("尚未检查", "Not checked yet")
        case .off, .signedOut, .unsupported: return ""
        }
    }
}

extension BCDGameDetails {
    var deckCloudStatus: DeckCloudStatus? {
        DeckCloudStatus(cloud, names: cloudNames, problem: cloudProblem)
    }
}
