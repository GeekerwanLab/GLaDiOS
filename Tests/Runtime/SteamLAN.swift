// SPDX-License-Identifier: GPL-3.0-only
// The preview uses only the UI enum. Compare it with the live transport too.
import Foundation

@main
enum SteamLANChecks {
    static func main() {
        let name = SteamLANSetting.deviceName
        precondition(name == "GLaDiOS")
        precondition(SteamLANSetting.clientIDKey == "madeira.steam.lanClientID")
        let off = BCDSteamLAN.detail(on: false)
        let on = BCDSteamLAN.detail(on: true)
        precondition(off != on)
        for text in [off, on] {
            precondition(text.contains(DeckLanguage.isChinese ? "「\(name)」" : "\"\(name)\""))
        }
        for text in [BCDSteamLAN.title, off, on, BCDSteamLAN.note] {
            precondition(!text.contains("BCD"))
        }
        print("Steam LAN settings and device name match")
    }
}
