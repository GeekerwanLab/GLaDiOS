// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension BCDGameDetails {
    // Navigation uses a copy. The backend still owns the original groups,
    // choice IDs, defaults, locks and text drafts.
    func deckGroup(_ id: String) -> BCDGameSettingGroup? {
        let target = id == DeckGameShortcut.upscaling.id ? DeckGameSubmenu.upscaling.id : id
        var group: BCDGameSettingGroup
        if let folder = DeckGameSubmenu.allCases.first(where: { $0.id == target }),
           let parent = groups.first(where: { $0.id == folder.parent }) {
            group = BCDGameSettingGroup(id: id, title: folder.title, symbol: parent.symbol,
                settings: parent.settings.filter { folder.contains($0.id) }, parent: parent.id)
        } else {
            guard let original = groups.first(where: { $0.id == id }) else { return nil }
            group = original
        }
        let priority = DeckGameSubmenu.priority(in: target)
        guard !priority.isEmpty else { return group }
        let folders = DeckGameSubmenu.visible(in: group.id, keys: group.settings.map(\.id))
        let links = folders.map { folder in
            BCDGameSetting(id: folder.id, title: folder.title, kind: .opens(.section(folder.id)))
        }
        let items = group.settings.filter { item in !folders.contains { $0.contains(item.id) } } + links
        let first = priority.compactMap { key in items.first { $0.id == key } }
        group.settings = first + items.filter { !priority.contains($0.id) }
        return group
    }
}

/// Retain live row actions and availability. The menu plan only decides where
/// to put them. Touch, a controller and the edge gesture share the same path.
struct DeckGameOptions {
    let plan: DeckGameMenu
    private let rows: [String:BCDGameRow]
    private let picks: [String:(DeckGameShortcut, BCDGameSetting)]
    private let hasCover: Bool

    /// Distinguish the tested configuration and reset page from Quick Picks.
    static var presetsTitle: String { deckText("游戏预设", "Game Presets") }

    @MainActor static func macDisplay(_ game: UInt32) -> BCDGameSettingGroup {
        let available = DeckMacSpatial.available
        let enabled = DeckMacFX.enabled(for: game)
        let row = BCDGameSetting(id: "deckMacSpatial", title: DeckMacSpatial.title,
            kind: .toggle, value: enabled ? "1" : "0", defaultValue: "0",
            note: available ? DeckMacSpatial.guide : DeckMacSpatial.unsupported,
            locked: available || enabled ? nil : DeckMacSpatial.unsupported)
        let glCompat = DeckMacGL.enabled(for: game)
        let glRow = BCDGameSetting(id: "deckMacGLCompat",
            title: deckText("桌面 OpenGL 兼容模式", "Desktop OpenGL Compatibility"),
            kind: .toggle, deckSearchAlias: DeckGameAliases.keywords["deckMacGLCompat"],
            value: glCompat ? "1" : "0", defaultValue: "0",
            note: deckText("为使用旧版桌面 OpenGL 的 Mac 游戏启用扩展兼容接口（含立即模式、矩阵栈和宽松像素格式）。GameMaker 游戏会自动启用；其他游戏遇到 OpenGL 报错或无法打开窗口时可尝试开启。下次启动游戏生效。",
                           "Enables extended desktop OpenGL compatibility (immediate mode, matrix stack, and relaxed pixel formats) for older Mac games. Enabled automatically for GameMaker games; try turning this on if another game fails with OpenGL errors or won’t open a window. Changes apply the next time you start the game."))
        let summary = available ? (enabled ? deckText("MetalFX 空域超分已开启", "MetalFX Spatial Upscaling On") :
                                              deckText("MetalFX 空域超分已关闭", "MetalFX Spatial Upscaling Off")) :
                                  DeckMacSpatial.unsupported
        return BCDGameSettingGroup(id: "display", title: deckText("显示", "Display"), symbol: "display",
                                   settings: [row, glRow], headline: summary)
    }

    static func macControls(_ game: UInt32) -> BCDGameSettingGroup {
        let direct = DeckMacPad.permitsNative(game)
        var routes = [
            BCDGameChoice(value: DeckMacPad.Route.xbox.rawValue, label: deckText("Xbox 手柄", "Xbox Controller")),
            BCDGameChoice(value: DeckMacPad.Route.keyboard.rawValue, label: deckText("键鼠映射", "Keyboard and Mouse"))
        ]
        if direct {
            routes.append(BCDGameChoice(value: DeckMacPad.Route.native.rawValue,
                                        label: deckText("外接手柄直连", "Native Controller")))
        }
        let note = deckText("默认将「完整手柄」和外接手柄合为一个 Xbox 手柄。游戏不支持手柄时可改用键鼠映射。",
                            "Full Controller and your external controller share one Xbox controller. For games without controller support, choose Keyboard and Mouse. ") +
            (direct ? deckText("直连时由游戏读取外接手柄，屏幕按键仍模拟键鼠。", "Native Controller lets the game read external controllers directly. Touch controls still send keys and mouse input. ") : "") +
            deckText("下次启动游戏生效。", "Changes apply the next time you start the game.")
        let row = BCDGameSetting(id: "deckMacPadKeys", title: deckText("手柄输入方式", "Controller Input"),
            kind: .choice(routes), deckSearchAlias: DeckGameAliases.keywords[direct ? "deckMacPadKeys" : "deckMacXbox"],
            value: DeckMacPad.route(game).rawValue, defaultValue: DeckMacPad.Route.xbox.rawValue, note: note)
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
        guard let parent=details.deckGroup(id)?.parent,
              let group=details.deckGroup(parent) else { return nil }
        let link=group.settings.first { $0.kind == .opens(.section(id)) }
        let focus=link.map { "game.panel.row."+$0.id } ?? "game.panel.back"
        return (parent,focus)
    }

    static func owner(of key: String, in group: BCDGameSettingGroup) -> String {
        DeckGameSubmenu.visible(in: group.id, keys: group.settings.map(\.id)).first { $0.contains(key) }?.id ?? group.id
    }

    static func describe(_ row: inout BCDGameRow, details: BCDGameDetails) {
        guard let folder = DeckGameSubmenu.allCases.first(where: { $0.id == row.id }),
              let items = details.deckGroup(folder.id)?.settings else { return }
        row.value = folder == .upscaling ? DeckUpscaling.summary(items)
            : deckText("\(items.count) 项", "\(items.count) options")
        row.changed = items.contains(where: \.changed)
    }

    init(_ items: [BCDGameRow], details: BCDGameDetails) {
        var shortcuts = Set<DeckGameShortcut>()
        var settings = [String:(DeckGameShortcut, BCDGameSetting)]()
        for shortcut in DeckGameShortcut.allCases {
            let setting: BCDGameSetting
            if shortcut == .upscaling {
                guard let display = details.deckGroup(shortcut.group), display.parent == nil,
                      let pick = DeckUpscaling.shortcut(in: display) else { continue }
                setting = pick
            } else {
                guard let (group, original) = details.setting(shortcut.rawValue),
                      group.id == shortcut.group, group.parent == nil else { continue }
                setting = original
            }
            guard !setting.destructive else { continue }
            switch setting.kind {
            case .choice(let choices) where !choices.isEmpty: break
            case .toggle where shortcut == .touch || shortcut == .upscaling: break
            case .opens(.section) where shortcut == .upscaling: break
            default: continue
            }
            shortcuts.insert(shortcut)
            settings[shortcut.id] = (shortcut, setting)
        }
        picks = settings
        hasCover = details.setting("cover")?.group.id == "library"
        plan=DeckGameMenu(items.map(\.id), shortcuts: shortcuts, cloudUnavailable: details.cloud == .unsupported)
        rows=Dictionary(items.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
    }

    func contents(_ folder:DeckGameFolder) -> [BCDGameRow] {
        (plan.folders[folder] ?? []).compactMap { rows[$0] }
    }

    @MainActor static func offersAspectFix(for game: BCDGame?) -> Bool {
        guard let game, BCDAchievementRoute(game) != nil else { return false }
        return BCDAspectRatioSource.backend?.hasAspectFix(for: game) == true
    }

    /// A result identifies the original page and row. No action (including
    /// toggle, repair, restore or removal) runs as a side effect of searching.
    @MainActor func matches(_ query: String, in details: BCDGameDetails, game: BCDGame?,
                 open: @escaping (BCDGameOptionsPage, String?, String) -> Void) -> [BCDGameSection] {
        let search = DeckMenuSearch(query)
        guard !search.isEmpty else { return [] }
        let otherLanguage = DeckLanguage.isChinese ? DeckLanguage.english : .chinese
        func rank(_ id: String, _ title: String, _ extra: String = "") -> DeckMenuSearch.Match? {
            let translated = Self.chinese?.localizedString(forKey: title, value: title, table: nil) ?? title
            return search.rank([title, translated, id, DeckGameAliases.keywords[id] ?? "", extra].joined(separator: " "))
        }
        var matches = [(rank: DeckMenuSearch.Match, row: BCDGameRow)]()
        func result(_ id: String, _ title: String, _ symbol: String?, _ detail: String,
                    _ page: BCDGameOptionsPage, focus: String? = nil, extra: String = "") {
            guard let score = rank(id, title, extra) else { return }
            let key = "find." + id
            let row = BCDGameRow(id: key, title: title, symbol: symbol, detail: detail, chevron: true,
                                 run: { open(page, focus, "game.panel.row." + key) })
            matches.append((score, row))
        }
        // Follow only links exposed by the current game. A new nested engine
        // page can be searchable without adding its ID to the root menu.
        func tab(for group: BCDGameSettingGroup) -> DeckGameTab? {
            var node = group
            var visited = Set<String>()
            while let parent = node.parent {
                guard visited.insert(node.id).inserted,
                      let next = details.groups.first(where: { $0.id == parent }),
                      next.settings.contains(where: { $0.kind == .opens(.section(node.id)) }) else { return nil }
                node = next
            }
            return plan.tab(for: "group." + node.id)
        }
        for group in details.groups {
            let key = "group." + group.id
            let label = Self.title(group, in: details)
            guard let tab = tab(for: group) else { continue }
            result(key, label, group.symbol, plan.parent(of: key)?.title ?? tab.title, .group(group.id))
            let submenus = DeckGameSubmenu.visible(in: group.id, keys: group.settings.map(\.id))
            for menu in submenus {
                result(menu.id, menu.title, group.symbol, label, .group(menu.id), extra: menu.title(in: otherLanguage))
            }
            for setting in group.settings {
                if case .opens(.section) = setting.kind { continue }
                let submenu = submenus.first { $0.contains(setting.id) }
                let target: BCDGameOptionsPage
                switch setting.kind {
                case .choice where setting.locked == nil, .text where setting.locked == nil:
                    target = .setting(setting.id)
                default: target = .group(submenu?.id ?? group.id)
                }
                let focus = target.choiceID == nil ? "game.panel.row." + setting.id : nil
                result(setting.id, setting.title, group.symbol, submenu?.title ?? label, target,
                       focus: focus, extra: [setting.heading, setting.deckSearchAlias].compactMap { $0 }.joined(separator: " "))
                if group.id == "display", setting.id == "resolution" {
                    let title = deckText("画幅修复", "Aspect Ratio Fix")
                    if rank("aspect-fix", title) != nil, Self.offersAspectFix(for: game) {
                        result("aspect-fix", title, "aspectratio", label, .group(group.id), focus: "game.panel.row.aspect-fix")
                    }
                }
            }
        }
        for tab in plan.tabs {
            for key in plan.sections(in: tab).flatMap(\.items) {
                let folder = DeckGameFolder.allCases.first { $0.id == key }
                if let folder {
                    result(key, folder.title, folder.symbol, tab.title, .folder(folder), extra: folder.title(in: otherLanguage))
                }
                for id in folder.flatMap({ plan.folders[$0] }) ?? [key] where !id.hasPrefix("group.") {
                    guard let item = rows[id] else { continue }
                    let page: BCDGameOptionsPage
                    switch id {
                    case "cloud": page = .cloud
                    case "recommended": page = .recommended
                    case "tuning": page = .tuning
                    case "config": page = .config
                    default: page = folder.map(BCDGameOptionsPage.folder) ?? .root(tab)
                    }
                    let focus: String?
                    switch page {
                    case .folder, .root: focus = item.focusID
                    default: focus = nil
                    }
                    result(id, item.title, item.symbol, folder?.title ?? tab.title, page, focus: focus)
                    if id == "tuning", let tuning = details.tuning, tuning.on, tuning.performance != nil {
                        result("tuning.performance", deckText("性能探索", "Performance Tuning"),
                               "speedometer", item.title, .performance(shortcut: false))
                    }
                }
            }
        }
        guard let best = matches.map(\.rank).min() else { return [] }
        let top = matches.filter { $0.rank == best }.map(\.row)
        let more = matches.filter { $0.rank != best }.sorted { $0.rank < $1.rank }.map(\.row)
        return [BCDGameSection(title: deckText("匹配选项", "Matching Options"), rows: top),
                BCDGameSection(title: deckText("相关选项", "Related Options"), rows: more)].filter { !$0.rows.isEmpty }
    }

    private static let chinese = Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj")
        .flatMap(Bundle.init(url:))

    func root(_ tab: DeckGameTab, show: @escaping (BCDGameOptionsPage, String?) -> Void,
              row: (BCDGameSetting) -> BCDGameRow) -> [BCDGameSection] {
        plan.sections(in: plan.visibleTab(tab)).map { group in
            let items=group.items.compactMap { key -> BCDGameRow? in
                if let (shortcut, setting) = picks[key] {
                    // The full note is still on the choice page. Keep locks,
                    // warnings and feedback visible even in the compact list.
                    var item = row(setting)
                    item.id = key
                    item.symbol = shortcut.symbol
                    if setting.locked == nil && item.detail == setting.note { item.detail = nil }
                    if case .choice = setting.kind {
                        item.value = setting.choices.first { $0.value == setting.value }?.label ?? setting.value
                        item.run = { show(.quickChoice(setting.id), nil) }
                    } else if case .opens(.section) = setting.kind {
                        item.run = { show(.group(key), nil) }
                    }
                    return item
                }
                if let row=rows[key] { return row }
                guard let folder=DeckGameFolder.allCases.first(where: { $0.id==key }) else { return nil }
                let children=contents(folder)
                return BCDGameRow(id:key,title:folder.title,symbol:folder.symbol,
                    value:deckText("\(children.count) 项", "\(children.count) options"),
                    detail:folder.summary(of:children.map(\.id), hasCover:hasCover),
                    changed:children.contains(where:\.changed),chevron:true,
                    run:{ show(.folder(folder), nil) })
            }
            return BCDGameSection(title:group.title,rows:items)
        }
    }
}

private extension DeckGameShortcut {
    var symbol: String {
        switch self {
        case .resolution: "display"
        case .fps: "speedometer"
        case .framegen: "square.stack.3d.up"
        case .upscaling: "arrow.up.left.and.arrow.down.right"
        case .orientation: "rotate.right"
        case .hud: "chart.xyaxis.line"
        case .touch: "hand.tap"
        case .volume: "speaker.wave.2"
        }
    }
}
