// SPDX-License-Identifier: GPL-3.0-only
// Compile with the assembled sources using Tests/Deployment/check_display.py.
import Foundation

@main enum DisplayChecks {
    static func main() throws {
        var checks = 0
        func expect(_ condition: Bool, _ name: String) {
            precondition(condition, name)
            checks += 1
        }
        func chinese(_ s: String) -> Bool {
            s.range(of: "[一-龥]",options:.regularExpression) != nil
        }
        let zh = DeckLanguage.isChinese
        expect(DeckLanguage.current.rawValue == CommandLine.arguments.last, "Language override was ignored")
        let sessions = [
            // Desktop, records play, Dock game, installs only, game orientation.
            (false, true, false, false, true),   // Local game
            (false, true, true, false, true),    // Saved Steam game
            (true, false, true, false, true),    // Temporary Dock desktop hosting a game
            (true, true, false, false, false),   // Windows desktop
            (false, false, false, false, false), // Installer or tool
            (false, true, true, true, false),
            (true, false, true, true, false)
        ]
        let preferences: [String?] = [nil, "", "off", "landscape", "landscape-camera-left", "landscape-camera-right", "unknown"]
        for (desktop, remember, dock, installsOnly, game) in sessions {
            let playing = BCDOrientationRules.isGame(desktop: desktop, remember: remember, dock: dock, installsOnly: installsOnly)
            expect(playing == game, "Only games require landscape")
            for global in preferences {
                for local in preferences {
                    let saved = BCDOrientationRules.effective(global: global, game: local)
                    let expected = BCDOrientationChoice(rawValue: local ?? "") ?? BCDOrientationChoice(setting: global)
                    let actual = BCDOrientationRules.sessionChoice(saved, playing: playing)
                    expect(actual == (game ? .landscape : expected), "Legacy orientation scope")
                }
            }
        }
        expect(BCDOrientationChoice.free.label == (zh ? "跟随设备" : "Follow the device"), "Desktop orientation label")
        // Check the actual VoiceOver label, including generated frames and
        // the displayed rounding threshold. The numeric panel stays unchanged.
        let hudCases: [(Double, Double, String, String, String)] = [
            (0, 0, "–", "还没有画面", "No frames yet"),
            (1, 0, "1", "每秒 1 帧", "1 frame a second"),
            (2, 0, "2", "每秒 2 帧", "2 frames a second"),
            (59.9, 0.49, "60", "每秒 60 帧", "60 frames a second"),
            (1.4, 0.5, "1+1", "游戏每秒渲染 1 帧，另外生成 1 帧", "1 frame a second, and 1 more made by frame generation"),
            (29.8, 14.9, "30+15", "游戏每秒渲染 30 帧，另外生成 15 帧", "30 frames a second, and 15 more made by frame generation"),
        ]
        for (fps, made, number, chineseRate, englishRate) in hudCases {
            var data = BCDHUDData()
            data.fps = fps
            data.madeFps = made
            let plan = BCDHUDRows.plan(layout: .pulse, custom: BCDHUDCustom(), data: data, width: 320)
            expect(plan?.spoken == (zh ? chineseRate : englishRate), "Spoken frame rate")
            expect(BCDHUDRules.rate(data) == number, "Displayed frame rate")
        }
        let clients = BCDDockComponents.builds
        expect(clients.map(\.id) == [202601, 202609, 202611], "Keep the Steam client IDs stable")
        expect(clients.map(\.short) == (zh ? ["2026.01", "2026.09", "2026.11"] : ["Jan 2026", "Sep 2026", "Nov 2026"]),
               "Localized compact Steam client labels")
        expect(clients.map(\.title) == (zh ? ["2026 年 1 月", "2026 年 9 月", "2026 年 11 月"] :
                                        ["January 2026", "September 2026", "November 2026"]), "Steam client titles")
        for client in clients {
            expect(client.detail.hasPrefix(client.title), "Steam client description matches the selected language")
        }
        for count in [0, 1, 2] {
            let suffix = count == 1 ? "" : "s"
            expect(PrefixCounts.plural(count, "file") == (zh ? "\(count) 个文件" : "\(count) file\(suffix)"), "File count")
            expect(PrefixCounts.plural(count, "save folder") == (zh ? "\(count) 个存档文件夹" : "\(count) save folder\(suffix)"), "Save folder count")
            let notice = BCDCrashOffer(title: "Game", minutes: 0, background: true, seconds: count)
            expect(notice.message.contains(zh ? "\(count) 秒后" : "\(count) second\(suffix) after"), "Startup duration")
        }
        let presets = try JSONDecoder().decode([BCDThemeProfile].self,
            from: Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        let themes = presets + [.edition, .editionDark, .generated(main:.init(red:0.4,green:0.5,blue:0.6))]
        expect(themes.count == 9, "Unexpected preset list")
        expect(BCDThemeProfile.original.displayName == (zh ? "深蓝橙眼" : "Midnight Orange"), "Reset theme title")
        expect(BCDThemeProfile.edition.displayName == (zh ? "瓷白橙眼" : "Porcelain Orange"), "Light theme title")
        expect(Set(themes.map(\.displayName)).count == themes.count, "Non-unique titles")
        for profile in [BCDThemeProfile.edition, .editionDark] {
            _ = try profile.validated()
            expect(profile.colors["accent"] == "#FFAD24" && profile.colors["onAccent"] == "#091321", "Eye and ink")
            for fill in ["accent", "accentSecondary"] {
                expect(profile.rgb("onAccent").contrast(with: profile.rgb(fill)) >= 4.5, "Action contrast on \(fill)")
            }
            for background in ["ground", "groundTop", "panel", "surface", "surfaceRaised"] {
                for role in ["text", "textSoft", "accentSoft", "success", "warning", "danger"] {
                    expect(profile.rgb(role).contrast(with: profile.rgb(background)) >= 4.5, "\(role) on \(background)")
                }
            }
        }
        let suite = "GLaDiOS.DisplayChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let design = BCDInterfaceDesign(defaults: defaults, systemDark: false)
        func reopen() -> BCDThemeStore { BCDThemeStore(defaults: defaults, presets: presets, design: design) }
        let appearance = reopen()
        expect(appearance.displayed == .edition, "Light default")
        expect(appearance.displayedProfiles.map(\.id).filter { $0 == "bcd-arcade" }.count == 1, "Duplicate stock profile")
        appearance.setArcadeDark(true)
        expect(reopen().displayed == .editionDark, "Dark default")
        design.edition = false
        expect(appearance.displayed == .editionDark, "Classic layout default")
        appearance.select("bcd-violet")
        expect(reopen().displayed.id == "bcd-violet", "Preserve explicit legacy selection")
        appearance.select("bcd-arcade")
        expect(reopen().displayed == .original, "Restore stock in classic layout")
        design.edition = true
        appearance.setArcadeDark(false)
        try appearance.saveAs("My profile")
        let savedID = appearance.current.id
        appearance.resetColors()
        let restored = reopen()
        expect(restored.displayed == .edition && restored.saved.map(\.id) == [savedID], "Reset should retain saved profiles")
        restored.select(savedID)
        restored.deleteCurrent()
        expect(reopen().displayed == .edition && reopen().saved.isEmpty, "Deleting a profile should recover the stock palette")
        var malformed = BCDThemeProfile.original
        malformed.colors["accent"] = "#zzzzzz"
        do {
            _ = try malformed.validated()
            preconditionFailure("Invalid color accepted")
        } catch {
            expect(error.localizedDescription.contains("#FFAD24") && chinese(error.localizedDescription) == zh,
                   "Localized invalid color example")
        }
        for theme in themes {
            expect(chinese(theme.displayName) == zh,"Unlocalized theme \(theme.id)")
            let saved = try JSONEncoder().encode(theme)
            let read = try JSONDecoder().decode(BCDThemeProfile.self,from:saved)
            expect(read == theme && read.name == theme.name,"Theme persistence")
            expect(!String(decoding:saved,as:UTF8.self).contains("displayName"),"Presentation marker leaked")
        }
        for name in ["Arcade Ink","Forest","BCD Violet","我的方案 2"] {
            var imported=BCDThemeProfile.original
            imported.id="example-import"
            imported.name=name
            let saved=try JSONEncoder().encode(imported)
            let restored=try BCDThemeProfile.decode(saved)
            expect(restored.displayName == name,"User-defined name changed")
        }
        for invalid in [Data("{}".utf8),Data(count:65537)] {
            do {
                _ = try BCDThemeProfile.decode(invalid)
                preconditionFailure("Invalid data accepted")
            } catch { expect(chinese(error.localizedDescription) == zh,"Untranslated validation message") }
        }

        var reading=BCDPadReading(rightX:0.31,rightY: -0.12,rightTrigger:0.84)
        expect(reading.deckTestLines.first == (zh ? "上次按键  无" : "Last button  None"),"No controller activity")
        reading.noteLast(BCDPadControl.a.title(.playStation),.a)
        let lines=reading.deckTestLines
        expect(lines == (zh ? ["上次按键  叉号键","左摇杆  X +0.00  Y +0.00",
                       "右摇杆  X +0.31  Y -0.12","扳机键  L 0.00  R 0.84"] :
                       ["Last button  Cross","Left stick   X +0.00  Y +0.00",
                        "Right stick  X +0.31  Y -0.12","Triggers     L 0.00  R 0.84"]),"Input readout")
        expect(reading.lastControl == .a && reading.presses==1,"Hardware event changed")
        expect(BCDPadControl.leftStick.rawValue=="leftStick","Stored controller key changed")
        expect(BCDPadControl.a.title(.xbox)=="A" && BCDPadControl.rightTrigger.title(.xbox)=="RT","Controller legends")
        expect(BCDPadRules.dpadWords(x:1,y:0)?.hasPrefix(zh ? "方向键 右" : "D-pad Right")==true,"Direction title")
        expect(BCDPadRules.dpadWords(x:0,y:0)==nil,"Unexpected neutral input")
        expect(BCDPadRules.sends(.leftStick)==["W","A","S","D"],"Controller mapping changed")

        let instant = Date(timeIntervalSince1970:1_735_732_800)
        let components = BCDFormat.civil(instant)
        let time = BCDFormat.dateTime(instant)
        if zh {
            expect(time.contains("年") && time.contains("月") && time.contains("日"),"Date unlocalized")
            expect(time.contains(String(components.day)+"日"),"Local calendar mismatch")
        } else {
            expect(time.contains("\(components.year)-\(components.month)-\(components.day)"), "Local date")
        }
        let relative = zh ? [(5,"刚刚"),(119,"1 分钟前"),(3_700,"1 小时前"),(173_000,"2 天前")] :
                            [(5,"just now"),(119,"1 min ago"),(3_700,"1 h ago"),(173_000,"2 d ago")]
        for (s,title) in relative {
            expect(BCDFormat.ago(instant,now:instant.addingTimeInterval(Double(s))) == title,"Relative time")
        }
        expect(BCDFormat.dayWord(instant,now:instant) == (zh ? "今天" : "Today"),"Today")
        expect(BCDFormat.dayWord(instant,now:instant.addingTimeInterval(86400)) == (zh ? "昨天" : "Yesterday"),"Yesterday")
        expect(BCDFormat.fileStamp(instant).range(of:#"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}$"#,options:.regularExpression) != nil,"Filename changed")

        let item = BCDWorkshopListing(id: 1, title: "Map 2", bytes: 48_000_000)
        let keep = BCDWorkshop.question(.unsubscribeKeep, item)
        let remove = BCDWorkshop.question(.unsubscribeAndRemove, item)
        let unsubscribe = zh ? "「\(item.title)」将从 Steam 账户的订阅中移除，电脑上也会取消订阅。"
                             : "\"\(item.title)\" leaves your Steam account's subscriptions, so it leaves your PC's too. "
        let kept = zh ? "相关文件将保留在本机。" : "Its files stay on this device."
        let deleted = zh ? "GLaDiOS 会删除这台设备上的相关文件。" : "GLaDiOS deletes its files from this device."
        expect(keep?.message == unsubscribe + kept && keep?.destructive == false,
               "Workshop unsubscribe keeping files")
        expect(remove?.message == unsubscribe + deleted && remove?.destructive == true,
               "Workshop unsubscribe removing files")

        for (program, window, target) in [(452, 448, 512), (419, 128, 448)] {
            let warning = ExitWords.windowTooSmall(programMiB: program, windowMB: window) ?? ""
            let english = "The game quit with Windows error 0xC0000018 (conflicting addresses). The game's program is \(program) MB "
                + "and needs that much room at its fixed address, but its settings keep \(window) MB for it. "
                + "Set exe-window-mb to \(target) in the game's settings, or tap Reset to Recommended after updating GLaDiOS."
            let chinese = "游戏退出，Windows 错误 0xC0000018（地址冲突）。游戏程序需要在固定地址分配 \(program) MB，"
                + "但当前设置只预留了 \(window) MB。请在游戏设置中将 exe-window-mb 设为 \(target)，或在更新 GLaDiOS 后轻点“恢复推荐设置”。"
            expect(warning == english, "Executable window warning source")
            expect(ChineseInterface.display(warning) == (zh ? chinese : english), "Executable window warning translation")
        }

        let modules = [
            BCDReadinessModule(file:"app.exe",is64:true,imports:["steam_api64.dll","nvlowlatencyvk.dll","mfc140u.dll","mscoree.dll"]),
            BCDReadinessModule(file:"test.exe",is64:false,imports:["mfc140.dll"])
        ]
        var caps = BCDReadinessProvided()
        caps.increasedMemory=false
        caps.extendedVA=false
        let findings=BCDReadiness.evaluate(modules:modules,files:[],provided:caps,mainFile:"test.exe")
        expect(Set(findings.map(\.id)) == ["steamapi","nvlowlatency","mfc64","mfc32","mono","wow-window"],"Readiness keys")
        for item in findings {
            expect(chinese(item.text) == zh && item.text.contains(".exe"),"Missing translated launch explanation")
        }
        expect(BCDReadiness.note(findings)?.contains(zh ? "详见日志" : "more in the log")==true,"Summary translation")
        let ready = BCDReadiness.evaluate(modules:modules,files:["steam_api64.dll","nvlowlatencyvk.dll","mfc140u.dll","mfc140.dll"],provided:BCDReadinessProvided(wineMono:true))
        expect(ready.isEmpty,"Supplied components should not be flagged")
        expect(BCDBackgroundCPU.standardPercent==50,"CPU default")
        expect(BCDBackgroundCPU.choices(current:"").map(\.value)==["","65","80","100","0"],"Step order")
        expect(BCDBackgroundCPU.stored("50")==nil && BCDBackgroundCPU.stored("65")=="65","CPU key storage")
        expect(chinese(BCDPadAuto.note) == zh && chinese(BCDPadAuto.switchedBack) == zh,"Controller help")
        print("\(checks) \(DeckLanguage.current.rawValue) display, preset, time, readiness and setting checks passed")
    }
}
