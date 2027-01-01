// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class MenuTests: XCTestCase {
    func testFiltersAreIndependentOfLocationAndSort() {
        var query=DeckQuery(text:"Port",scope:.installed,order:.size,source:"steam",collection:"weekend",hide32Bit:true)
        XCTAssertTrue(query.hasFilters)
        query.clearFilters()
        XCTAssertEqual(query,DeckQuery(text:"Port",scope:.installed,order:.size,collection:"weekend"))
        XCTAssertFalse(query.hasFilters)
        XCTAssertTrue(query.isRestricted)
        query.show(.pinned)
        XCTAssertEqual(query,DeckQuery(scope:.pinned,order:.size))
        query.show()
        XCTAssertFalse(query.isRestricted)
        XCTAssertEqual(query.order,.size)
    }

    func testSettingsSearchCombinesTermsWithoutLosingPunctuation() {
        XCTAssertTrue(DeckMenuSearch("  ").matches("任意页面"))
        XCTAssertTrue(DeckMenuSearch("ｖＰＮ  配对").matches("JIT 与 VPN 设备配对"))
        XCTAssertTrue(DeckMenuSearch("Ｃ＋＋").matches("Visual C++"))
        XCTAssertFalse(DeckMenuSearch("C++").matches("Controls"))
        XCTAssertFalse(DeckMenuSearch("VPN 图形").matches("JIT 与 VPN"))
        XCTAssertTrue(DeckMenuSearch("帧率 FPS").matches("分辨率和帧率上限 fps"))
        XCTAssertEqual(DeckMenuSearch("ＬＵＴ").rank("3D LUT"), .word)
        XCTAssertNil(DeckMenuSearch("LUT").rank("resolution"))
        XCTAssertFalse(DeckMenuSearch("RAM").matches("frame generation"))
        XCTAssertTrue(DeckMenuSearch("LUT").matches("3DLUT"))
        XCTAssertTrue(DeckMenuSearch("FPS").matches("限制为60FPS帧率"))
        XCTAssertEqual(DeckMenuSearch("pad").rank("gamepad"), .substring)
        XCTAssertEqual(DeckMenuSearch("帧率").rank("帧率上限"), .prefix)
        XCTAssertEqual(DeckMenuSearch("备份").rank("修复、备份，导出"), .word)
        XCTAssertEqual(DeckMenuSearch("C++").rank("Visual C++"), .word)
        XCTAssertNil(DeckMenuSearch("missing").rank("音量 volume"))
        XCTAssertNil(DeckMenuSearch("  ").rank("anything"))
    }

    func testSectionHopsFollowFilteredGroups() {
        typealias Group=DeckMenuGroup<String>
        let groups=[Group("常用",["accounts","graphics"]),Group("兼容性",[]),
                    Group("高级",["developer"]),Group("支持",["logs","about"])]
        let filtered=groups.compactMap { $0.keeping { $0 != "developer" } }
        XCTAssertEqual(filtered.map(\.title),["常用","支持"])
        XCTAssertEqual(Group.jump(from:"graphics",by:1,in:filtered),"logs")
        XCTAssertEqual(Group.jump(from:"about",by:1,in:filtered),"accounts")
        XCTAssertEqual(Group.jump(from:"accounts",by:-1,in:filtered),"logs")
        XCTAssertNil(Group.jump(from:"developer",by:1,in:filtered))
        XCTAssertNil(Group.jump(from:"accounts",by:1,in:[groups[0]]))
        XCTAssertNil(Group.jump(from:"accounts",by:-1,in:[]))
    }

    func testGameMenuKeepsEveryAvailableActionExactlyOnce() {
        let common=["group.display","group.controls","group.sound","group.download","cloud","recommended"]
        let remove=["remove","deleteGameFiles"]
        let keys=remove+DeckGameFolder.allCases.flatMap(\.keys)+common+["group.future","future"]
        let menu=DeckGameMenu(keys)
        XCTAssertEqual(menu.tabs, [.recommended, .settings, .manage])
        XCTAssertEqual(menu.sections(in:.recommended).flatMap(\.items), ["group.download","cloud"])
        XCTAssertEqual(menu.sections(in:.settings).first?.items,["group.display","group.controls","group.sound","folder.launch"])
        XCTAssertEqual(menu.sections(in:.manage).last?.items,remove)
        XCTAssertEqual(menu.folders.count,DeckGameFolder.allCases.count)
        let roots=menu.tabs.flatMap { menu.sections(in:$0).flatMap(\.items) }
        let direct=roots.filter { !$0.hasPrefix("folder.") }
        XCTAssertEqual(direct.sorted(),(common+["group.future","future"]+remove).sorted())
        XCTAssertEqual((direct+menu.folders.values.flatMap { $0 }).sorted(),keys.sorted())
        XCTAssertEqual(menu.parent(of:"config"),.compatibility)
        XCTAssertEqual(menu.parent(of:"tuning"),.compatibility)
        XCTAssertEqual(menu.parent(of:"group.gyro"),.input)
        XCTAssertEqual(menu.parent(of:"restore"),.files)
        XCTAssertEqual(menu.parent(of:"shortcut"),.management)
        XCTAssertEqual(menu.parent(of:"report"),.support)
        XCTAssertNil(menu.parent(of:"remove"))
        for key in keys + roots { XCTAssertNotNil(menu.tab(for:key), key) }
        XCTAssertEqual(menu.tab(for:"group.gyro"),.settings)
        XCTAssertEqual(menu.tab(for:"config"),.settings)
        XCTAssertEqual(menu.tab(for:"folder.compatibility"),.settings)
        XCTAssertEqual(menu.tab(for:"group.help"),.manage)
        XCTAssertEqual(menu.tab(for:"restore"),.manage)
        XCTAssertNil(menu.tab(for:"missing"))
    }

    func testRecommendationsFollowCapabilitiesAndKeepTheOriginalGroups() {
        let groups = ["group.controls", "group.display", "group.sound"]
        let menu = DeckGameMenu(groups + ["cloud","recommended","remove","config","report"],
                                shortcuts:Set(DeckGameShortcut.allCases))
        let quick = menu.sections(in:.recommended).flatMap(\.items)
        XCTAssertEqual(quick, ["quick.resolution","quick.fps","quick.framegen","quick.upscaling","quick.orientation",
                               "quick.hud","quick.touch","quick.sound.volume","cloud"])
        XCTAssertEqual(menu.tab(for:"recommended"),.settings)
        XCTAssertEqual(menu.tab(for:"config"),.settings)
        for key in groups { XCTAssertEqual(menu.tab(for:key),.settings) }
        for key in ["remove","report"] { XCTAssertEqual(menu.tab(for:key),.manage) }
        for key in quick { XCTAssertEqual(menu.tab(for:key),.recommended) }

        let native = DeckGameMenu(["group.display","group.library"], shortcuts:[.orientation,.volume,.touch])
        XCTAssertEqual(native.sections(in:.recommended).flatMap(\.items),["quick.orientation"])
        let audio = DeckGameMenu(["group.sound"], shortcuts:[.volume])
        XCTAssertEqual(audio.sections(in:.recommended).first?.title, DeckLanguage.isChinese ? "声音" : "Sound")
        let limited = DeckGameMenu(["group.display","group.display","group.future"], shortcuts:[.touch])
        XCTAssertEqual(limited.tabs,[.settings])
        XCTAssertEqual(limited.visibleTab(.recommended),.settings)
        XCTAssertEqual(limited.sections(in:.settings).flatMap(\.items),["group.display","group.future"])
        XCTAssertEqual(DeckGameMenu(["deleteGameFiles"]).visibleTab(.recommended),.manage)
        XCTAssertEqual(DeckGameMenu(["group.download"]).tabs,[.recommended])
        let unsupported = DeckGameMenu(["group.download", "cloud", "backup"], cloudUnavailable: true)
        XCTAssertEqual(unsupported.sections(in: .recommended).flatMap(\.items), ["group.download"])
        XCTAssertEqual(unsupported.tab(for: "cloud"), .manage)
        XCTAssertEqual(unsupported.folders[.files], ["backup", "cloud"])
        XCTAssertEqual(DeckGameMenu(["cloud"], cloudUnavailable: true).tabs, [.manage])
        XCTAssertTrue(DeckGameMenu([],shortcuts:Set(DeckGameShortcut.allCases)).tabs.isEmpty)
    }

    func testLiveOptionsUseOnlyExamplesOfferedByThisGame() {
        let menu=DeckGameMenu(["group.launch","group.start","group.help","group.dlc","group.version",
                               "group.components","group.desktop","group.savebackups","repair","group.gog-galaxy"])
        XCTAssertEqual(menu.parent(of:"group.start"),.launch)
        XCTAssertEqual(menu.tab(for:"group.help"),.manage)
        XCTAssertNil(menu.parent(of:"group.help"))
        XCTAssertEqual(menu.parent(of:"group.gog-galaxy"),.management)
        XCTAssertEqual(menu.parent(of:"group.components"),.compatibility)
        XCTAssertEqual(menu.parent(of:"group.savebackups"),.files)
        XCTAssertEqual(DeckGameFolder.files.summary(of:menu.folders[.files] ?? []),DeckLanguage.isChinese ? "自动备份、修复" : "Automatic Backups, Repair")
        XCTAssertNil(DeckGameFolder.files.summary(of:["group.location","group.saveplace"]))
        let library = ["group.library","group.steam"]
        XCTAssertEqual(DeckGameFolder.management.summary(of:library), "Steam")
        XCTAssertEqual(DeckGameFolder.management.summary(of:library,hasCover:true), DeckLanguage.isChinese ? "封面、Steam" : "Cover, Steam")
        XCTAssertEqual(DeckGameFolder.launch.summary(of:menu.folders[.launch] ?? []),DeckLanguage.isChinese ? "启动方式与参数、启动规则" : "Launch Method & Arguments, Launch Rules")
        XCTAssertEqual(DeckGameFolder.input.summary(of:["group.pencil","group.gestures"]),DeckLanguage.isChinese ? "触控手势、Apple Pencil" : "Touch Gestures, Apple Pencil")
        XCTAssertEqual(DeckGameFolder.input.summary(of:DeckGameFolder.input.keys)?.split(separator:DeckLanguage.isChinese ? "、" : ",").count,3)
    }

    func testNoEmptyOrSingleActionSubmenus() {
        XCTAssertTrue(DeckGameMenu([]).tabs.isEmpty)
        for key in ["group.download","group.launch","group.start","group.gyro","group.steam","config","restore","remove","new"] {
            let menu=DeckGameMenu([key])
            XCTAssertTrue(menu.folders.isEmpty)
            XCTAssertEqual(menu.tabs.count,1)
            XCTAssertEqual(menu.tabs.flatMap { menu.sections(in:$0).flatMap(\.items) },[key])
            XCTAssertNil(menu.parent(of:key))
        }
        let pair=DeckGameMenu(["group.display","group.compat","config","group.steam"])
        XCTAssertEqual(pair.sections(in:.settings).flatMap(\.items),["group.display","folder.compatibility"])
        XCTAssertEqual(pair.sections(in:.manage).flatMap(\.items),["group.steam"])
        XCTAssertEqual(pair.folders[.compatibility],["group.compat","config"])
    }

    func testDetailMenusOnlyFoldRelatedRowsWhenTheySaveSpace() {
        let display = ["resolution","scaling","orientation","fps","framegen","bcd-fx-mode","metalfx-upscale","bcd-fx-input",
                       "bcd-fx-temporal","bcd-fx-summary","presentfx","postfx-preset","postfx-lut","future"]
        let controls = ["touch","opacity","size","controller","binds","env.MADEIRA_PAD_MODE","padauto","hud"]
        for (group, keys, expected) in [("display",display,[DeckGameSubmenu.upscaling,.effects]),
                                        ("controls",controls,[.touchLayout,.controller])] {
            let nodes = DeckGameSubmenu.visible(in: group, keys: keys)
            XCTAssertEqual(nodes,expected)
            let hidden = nodes.flatMap { node in keys.filter(node.contains) }
            XCTAssertEqual(hidden.count,Set(hidden).count)
            XCTAssertTrue(Set(hidden).isDisjoint(with:DeckGameSubmenu.priority(in:group)))
            if group == "display" {
                XCTAssertTrue(hidden.contains("bcd-fx-mode"))
                XCTAssertTrue(hidden.contains("metalfx-upscale"))
            }
            XCTAssertFalse(hidden.contains("future"))
        }
        XCTAssertEqual(DeckGameSubmenu.visible(in:"controls",keys:["opacity","padauto"]),[])
        XCTAssertEqual(DeckGameSubmenu.visible(in:"display",keys:["presentfx","bcd-fx-mode","bcd-fx-summary"]),[.upscaling])
        XCTAssertTrue(DeckGameSubmenu.visible(in:"unknown",keys:display+controls).isEmpty)
    }

    func testUpscalingKeepsBothMethodsAheadOfCustomFieldsAndReceipts() {
        let menu = DeckGameSubmenu.upscaling
        let modes = ["bcd-fx-mode", "metalfx-upscale"]
        XCTAssertEqual(DeckGameSubmenu.priority(in: menu.id), modes)
        XCTAssertEqual(DeckGameSubmenu.visible(in: "display", keys: modes), [menu])
        for mode in modes {
            XCTAssertTrue(DeckGameSubmenu.visible(in: "display", keys: [mode, "scaling", "presentfx"]).isEmpty)
        }
        XCTAssertEqual(Array(DeckGameSubmenu.priority(in: "display").prefix(4)), ["resolution", "fps", "framegen", menu.id])
        XCTAssertEqual(menu.title(in: .chinese), "超分")
        XCTAssertEqual(menu.title(in: .english), "Upscaling")
        for key in ["bcd-fx-source", "bcd-fx-input", "bcd-fx-spatial", "bcd-fx-actual", "bcd-fx-error"] {
            XCTAssertTrue(menu.contains(key), key)
        }
        for key in ["scaling", "framegen", "presentfx", "postfx-preset", "deckMacSpatial"] {
            XCTAssertFalse(menu.contains(key), key)
        }
    }
}
