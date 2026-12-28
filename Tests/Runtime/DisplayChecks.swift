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
        let presets = try JSONDecoder().decode([BCDThemeProfile].self,
            from: Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
        let themes = presets + [.edition, .editionDark, .generated(main:.init(red:0.4,green:0.5,blue:0.6))]
        expect(themes.count == 9, "Unexpected preset list")
        expect(Set(themes.map(\.displayName)).count == themes.count, "Non-unique titles")
        for theme in themes {
            expect(chinese(theme.displayName),"English theme \(theme.id)")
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
            } catch { expect(chinese(error.localizedDescription),"Untranslated validation message") }
        }

        var reading=BCDPadReading(rightX:0.31,rightY: -0.12,rightTrigger:0.84)
        expect(reading.deckTestLines.first=="上次按键  无","No controller activity")
        reading.noteLast(BCDPadControl.a.title(.playStation),.a)
        let lines=reading.deckTestLines
        expect(lines==["上次按键  叉号键","左摇杆  X +0.00  Y +0.00",
                       "右摇杆  X +0.31  Y -0.12","扳机键  L 0.00  R 0.84"],"Input readout")
        expect(reading.lastControl == .a && reading.presses==1,"Hardware event changed")
        expect(BCDPadControl.leftStick.rawValue=="leftStick","Stored controller key changed")
        expect(BCDPadControl.a.title(.xbox)=="A" && BCDPadControl.rightTrigger.title(.xbox)=="RT","Controller legends")
        expect(BCDPadRules.dpadWords(x:1,y:0)?.hasPrefix("方向键 右")==true,"Direction title")
        expect(BCDPadRules.dpadWords(x:0,y:0)==nil,"Unexpected neutral input")
        expect(BCDPadRules.sends(.leftStick)==["W","A","S","D"],"Controller mapping changed")

        let instant = Date(timeIntervalSince1970:1_735_732_800)
        let components = BCDFormat.civil(instant)
        let time = BCDFormat.dateTime(instant)
        expect(time.contains("年") && time.contains("月") && time.contains("日"),"Date unlocalized")
        expect(time.contains(String(components.day)+"日"),"Local calendar mismatch")
        for (s,title) in [(5,"刚刚"),(119,"1 分钟前"),(3_700,"1 小时前"),(173_000,"2 天前")] {
            expect(BCDFormat.ago(instant,now:instant.addingTimeInterval(Double(s))) == title,"Relative time")
        }
        expect(BCDFormat.dayWord(instant,now:instant)=="今天","Today")
        expect(BCDFormat.dayWord(instant,now:instant.addingTimeInterval(86400))=="昨天","Yesterday")
        expect(BCDFormat.fileStamp(instant).range(of:#"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}$"#,options:.regularExpression) != nil,"Filename changed")

        let item = BCDWorkshopListing(id: 1, title: "Map 2", bytes: 48_000_000)
        let keep = BCDWorkshop.question(.unsubscribeKeep, item)
        let remove = BCDWorkshop.question(.unsubscribeAndRemove, item)
        let unsubscribe = "「\(item.title)」将从 Steam 账户的订阅中移除，电脑上也会取消订阅。"
        expect(keep?.message == unsubscribe + "相关文件将保留在本机。" && keep?.destructive == false,
               "Workshop unsubscribe keeping files")
        expect(remove?.message == unsubscribe + "GLaDiOS 会删除这台设备上的相关文件。" && remove?.destructive == true,
               "Workshop unsubscribe removing files")

        for (program, window, target) in [(452, 448, 512), (419, 128, 448)] {
            let warning = ExitWords.windowTooSmall(programMiB: program, windowMB: window) ?? ""
            let english = "The game quit with Windows error 0xC0000018 (conflicting addresses). The game's program is \(program) MB "
                + "and needs that much room at its fixed address, but its settings keep \(window) MB for it. "
                + "Set exe-window-mb to \(target) in the game's settings, or tap Reset to Recommended after updating GLaDiOS."
            let chinese = "游戏退出，Windows 错误 0xC0000018（地址冲突）。游戏程序需要在固定地址分配 \(program) MB，"
                + "但当前设置只预留了 \(window) MB。请在游戏设置中将 exe-window-mb 设为 \(target)，或在更新 GLaDiOS 后轻点“恢复推荐设置”。"
            expect(warning == english, "Executable window warning source")
            expect(ChineseInterface.display(warning) == chinese, "Executable window warning translation")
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
            expect(chinese(item.text) && item.text.contains(".exe"),"Missing translated launch explanation")
        }
        expect(BCDReadiness.note(findings)?.contains("详见日志")==true,"Summary translation")
        let ready = BCDReadiness.evaluate(modules:modules,files:["steam_api64.dll","nvlowlatencyvk.dll","mfc140u.dll","mfc140.dll"],provided:BCDReadinessProvided(wineMono:true))
        expect(ready.isEmpty,"Supplied components should not be flagged")
        expect(BCDBackgroundCPU.standardPercent==50,"CPU default")
        expect(BCDBackgroundCPU.choices(current:"").map(\.value)==["","65","80","100","0"],"Step order")
        expect(BCDBackgroundCPU.stored("50")==nil && BCDBackgroundCPU.stored("65")=="65","CPU key storage")
        expect(chinese(BCDPadAuto.note) && chinese(BCDPadAuto.switchedBack),"Controller help")
        print("\(checks) Chinese display, preset, time, readiness and setting checks passed")
    }
}
