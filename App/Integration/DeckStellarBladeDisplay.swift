// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !BCD_PREVIEW
import Foundation

@MainActor enum DeckStellarBladeDisplay {
    static let key = "deckStellarBladeLighting"

    private static func lighting(_ entry: LibraryEntry) -> DeckStellarBladeLighting? {
        let fm = FileManager.default
        guard entry.steamAppID == DeckPoolLayout.stellarBladeID, entry.desktop != true,
              !entry.startsSteamGameDirectly,
              let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first,
              let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return DeckStellarBladeLighting(documents: docs, support: support)
    }

    static func setting(_ entry: LibraryEntry) -> BCDGameSetting? {
        guard let file = lighting(entry) else { return nil }
        let state = file.state
        let reason: String?
        switch state {
        case .off, .on: reason = nil
        case .missing:
            reason = deckText("请先运行一次《剑星》，退出后再设置。", "Run Stellar Blade once and quit before using this option.")
        case .busy:
            reason = deckText("请先退出正在运行的游戏。", "Quit the running game first.")
        case .custom:
            reason = deckText("检测到自定义或无法识别的配置，已保留原文件。",
                              "The configuration is customized or unreadable. The file was left unchanged.")
        }
        return BCDGameSetting(id: key, title: deckText("修复远景闪烁和黑块", "Fix distant flicker and black patches"),
                              kind: .toggle, value: state == .on ? "1" : "0", defaultValue: "0",
                              note: deckText("备份并修改本作的 Engine.ini。接触阴影和烟雾受光会有变化。关闭可还原未另行编辑的文件。",
                                             "Backs up and edits this game's Engine.ini. Contact shadows and smoke lighting may change. Turn off to restore the original if the file is still unedited."),
                              locked: reason)
    }

    static func apply(_ value: String, for entry: LibraryEntry) {
        guard value == "1" || value == "0", let file = lighting(entry) else { return }
        if !file.setEnabled(value == "1") {
            LogStore.shared.log("[stellar-blade] Could not safely update lighting settings", level: .error)
        }
    }
}
#endif
