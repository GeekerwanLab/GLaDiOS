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
        let common=["group.display","group.controls","group.sound","cloud","recommended"]
        let remove=["remove","deleteGameFiles"]
        let keys=remove+DeckGameFolder.allCases.flatMap(\.keys)+common+["group.future","future"]
        let menu=DeckGameMenu(keys)
        XCTAssertEqual(menu.sections.first?.items,["group.display","group.controls","group.sound","folder.launch","cloud","recommended"])
        XCTAssertEqual(menu.sections.last?.items,remove)
        XCTAssertEqual(menu.folders.count,DeckGameFolder.allCases.count)
        let roots=menu.sections.flatMap(\.items)
        let direct=roots.filter { !$0.hasPrefix("folder.") }
        XCTAssertEqual(direct,common+["group.future","future"]+remove)
        XCTAssertEqual((direct+menu.folders.values.flatMap { $0 }).sorted(),keys.sorted())
        XCTAssertEqual(menu.parent(of:"config"),.compatibility)
        XCTAssertEqual(menu.parent(of:"tuning"),.compatibility)
        XCTAssertEqual(menu.parent(of:"group.gyro"),.input)
        XCTAssertEqual(menu.parent(of:"restore"),.files)
        XCTAssertEqual(menu.parent(of:"shortcut"),.management)
        XCTAssertNil(menu.parent(of:"remove"))
    }

    func testLiveOptionsUseOnlyExamplesOfferedByThisGame() {
        let menu=DeckGameMenu(["group.launch","group.start","group.help","group.dlc","group.version",
                               "group.components","group.desktop","group.savebackups","repair","group.gog-galaxy"])
        XCTAssertEqual(menu.parent(of:"group.start"),.launch)
        XCTAssertEqual(menu.parent(of:"group.help"),.management)
        XCTAssertEqual(menu.parent(of:"group.gog-galaxy"),.management)
        XCTAssertEqual(menu.parent(of:"group.components"),.compatibility)
        XCTAssertEqual(menu.parent(of:"group.savebackups"),.files)
        XCTAssertEqual(DeckGameFolder.files.summary(of:menu.folders[.files] ?? []),DeckLanguage.isChinese ? "自动备份、修复" : "Automatic Backups, Repair")
        XCTAssertNil(DeckGameFolder.files.summary(of:["group.location","group.saveplace"]))
        XCTAssertEqual(DeckGameFolder.launch.summary(of:menu.folders[.launch] ?? []),DeckLanguage.isChinese ? "启动方式与参数、启动规则" : "Launch Method & Arguments, Launch Rules")
        XCTAssertEqual(DeckGameFolder.input.summary(of:["group.pencil","group.gestures"]),DeckLanguage.isChinese ? "触控手势、Apple Pencil" : "Touch Gestures, Apple Pencil")
        XCTAssertEqual(DeckGameFolder.input.summary(of:DeckGameFolder.input.keys)?.split(separator:DeckLanguage.isChinese ? "、" : ",").count,3)
    }

    func testNoEmptyOrSingleActionSubmenus() {
        XCTAssertTrue(DeckGameMenu([]).sections.isEmpty)
        for key in ["group.download","group.launch","group.start","group.gyro","group.steam","config","restore","remove","new"] {
            let menu=DeckGameMenu([key])
            XCTAssertTrue(menu.folders.isEmpty)
            XCTAssertEqual(menu.sections.flatMap(\.items),[key])
            XCTAssertNil(menu.parent(of:key))
        }
        let pair=DeckGameMenu(["group.display","group.compat","config","group.steam"])
        XCTAssertEqual(pair.sections.flatMap(\.items),["group.display","folder.compatibility","group.steam"])
        XCTAssertEqual(pair.folders[.compatibility],["group.compat","config"])
    }
}
