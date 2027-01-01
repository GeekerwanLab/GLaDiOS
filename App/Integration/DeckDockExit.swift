// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2027 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW
extension MadeiraDock.Report {
    /// Called only after the normal process and grace checks. A game exit
    /// code is local to that program. The Dock result describes the host.
    func deckOfflineExitHint(appID: Int?, file: String, status: UInt32,
                             presented: Bool, crashReported: Bool) -> String? {
        guard appID == 227300, file.lowercased() == "eurotrucks2.exe", status == 0x36,
              !presented, !crashReported,
              result == 0, fields["session-connection-result"] == "3",
              fields["session-offline-fallback"] == "1", fields["session-offline-listed"] == "1",
              fields["session-offline-entitled"] == "1", fields["session-offline-requested"] == nil,
              fields["session-authenticated-online"] == nil, fields["session-requested-app-listed"] == nil,
              fields["session-requested-app-entitled"] == nil,
              fields["launch-client-error"] == "0", fields["launch-game-running"] == "1",
              fields["launch-game-ended"] == "1" else { return nil }

        return deckText("Steam 连接失败，已切换到离线模式。《欧洲卡车模拟 2》在显示画面前退出（0x36）。请检查网络，完全关闭并重新打开 GLaDiOS，再联网启动游戏。",
                        "Steam couldn’t connect and switched to offline mode. Euro Truck Simulator 2 exited before showing a picture (0x36). Check your connection, close and reopen GLaDiOS, then start the game online.")
    }
}
#endif
