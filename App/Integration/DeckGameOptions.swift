// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Retain live row actions and availability. The menu plan only decides where
/// to put them. Touch, a controller and the edge gesture share the same path.
struct DeckGameOptions {
    let plan: DeckGameMenu
    private let rows: [String:BCDGameRow]

    static func macControls(_ game: UInt32) -> BCDGameSettingGroup {
        let required = DeckMacPad.requiresMapping(game)
        let row = BCDGameSetting(id: "deckMacPadKeys", title: deckText("外接手柄映射为键鼠", "Map Controller to Keyboard and Mouse"),
            kind: required ? .info : .toggle,
            value: required ? deckText("已启用", "Enabled") : (DeckMacPad.mapsToKeys(game) ? "1" : "0"),
            defaultValue: required ? deckText("已启用", "Enabled") : "0",
            note: (required ? deckText("为避免这款游戏启动时崩溃，手柄通过键鼠操作游戏。", "This game uses keyboard and mouse input from your controller to prevent a crash at startup. ") :
                deckText("默认由游戏直接读取手柄。游戏不支持手柄时可开启映射，下次启动生效。", "Games read the controller directly by default. For games without controller support, turn on mapping and restart the game. ")) +
                deckText("左摇杆控制 WASD，右摇杆移动鼠标，左右扳机分别为右键和左键，A 确认，B 返回。", "Use the left stick for WASD and the right stick to move the pointer. The left trigger right-clicks and the right trigger left-clicks. Press A to confirm or B to go back."))
        let bar = BCDGameSetting(id: "deckMacBar", title: deckText("游戏悬浮栏", "Floating Bar"), kind: .choice([
            BCDGameChoice(value: "", label: DeckPlayVisibility.global
                          ? deckText("跟随默认（显示）", "Default (Shown)") : deckText("跟随默认（隐藏）", "Default (Hidden)")),
            BCDGameChoice(value: "1", label: deckText("显示", "Show")),
            BCDGameChoice(value: "0", label: deckText("隐藏", "Hide"))
        ]), value: DeckMacPad.barOverride(game).map { $0 ? "1" : "0" } ?? "", note: DeckPlayVisibility.hint)
        return BCDGameSettingGroup(id: "controls", title: deckText("操控", "Controls"), symbol: "gamecontroller", settings: [bar, row])
    }

    static func title(_ group:BCDGameSettingGroup,in details:BCDGameDetails) -> String {
        if group.id=="launch" { return deckText("启动方式与参数", "Launch Method & Arguments") }
        if group.id=="start",details.groups.contains(where:{ $0.id=="launch" && $0.parent==nil }) { return deckText("启动规则", "Launch Rules") }
        return group.title
    }

    /// The Components page is opened by "setup.components", for example.
    /// The destination's ID alone need not identify a row in its parent.
    static func parentLink(to id:String,in details:BCDGameDetails) -> (group:String,focus:String)? {
        guard let parent=details.groups.first(where:{ $0.id==id })?.parent,
              let group=details.groups.first(where:{ $0.id==parent }) else { return nil }
        let link=group.settings.first { $0.kind == .opens(.section(id)) }
        let focus=link.map { "game.panel.row."+$0.id } ?? "game.panel.back"
        return (parent,focus)
    }

    init(_ items: [BCDGameRow]) {
        plan=DeckGameMenu(items.map(\.id))
        rows=Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
    }

    func contents(_ folder:DeckGameFolder) -> [BCDGameRow] {
        (plan.folders[folder] ?? []).compactMap { rows[$0] }
    }

    func root(open:@escaping (DeckGameFolder)->Void) -> [BCDGameSection] {
        plan.sections.map { group in
            let items=group.items.compactMap { key -> BCDGameRow? in
                if let row=rows[key] { return row }
                guard let folder=DeckGameFolder.allCases.first(where: { $0.id==key }) else { return nil }
                let children=contents(folder)
                return BCDGameRow(id:key,title:folder.title,symbol:folder.symbol,
                    value:deckText("\(children.count) 项", "Options: \(children.count)"),detail:folder.summary(of:children.map(\.id)),
                    changed:children.contains(where:\.changed),chevron:true,
                    run:{ open(folder) })
            }
            return BCDGameSection(title:group.title,rows:items)
        }
    }
}
