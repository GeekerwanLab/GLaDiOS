// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Build the displayed hierarchy and the controller's row order from the same
/// visible items. Empty groups never participate in shoulder-button navigation.
struct DeckMenuGroup<Item: Hashable>: Identifiable {
    let title: String
    let items: [Item]
    // Rows have a single owner. A language change must not recreate the group.
    var id: Item? { items.first }

    init(_ title: String, _ items: [Item]) {
        self.title = title
        self.items = items
    }

    func keeping(_ include: (Item) -> Bool) -> Self? {
        let visible = items.filter(include)
        return visible.isEmpty ? nil : Self(title,visible)
    }

    static func jump(from item: Item, by step: Int, in groups: [Self]) -> Item? {
        let visible = groups.filter { !$0.items.isEmpty }
        guard visible.count > 1, let i = visible.firstIndex(where: { $0.items.contains(item) }) else { return nil }
        return visible[(i + visible.count + step % visible.count) % visible.count].items.first
    }
}

struct DeckMenuSearch {
    private let terms: [String]
    private static func fold(_ text: String) -> String {
        text.folding(options:[.caseInsensitive,.widthInsensitive,.diacriticInsensitive],
                     locale:Locale(identifier:"zh_Hans_CN"))
    }
    init(_ query: String) {
        terms = Self.fold(query).split(whereSeparator:\.isWhitespace).map(String.init)
    }
    var isEmpty: Bool { terms.isEmpty }
    func matches(_ text: String) -> Bool {
        isEmpty || rank(text) != nil
    }

    /// Match whole aliases before fragments. For instance, "LUT" should
    /// land on a color table even though it also occurs in "resolution".
    enum Match: Int, Comparable {
        case word, prefix, substring

        static func < (lhs: Match, rhs: Match) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    func rank(_ text: String) -> Match? {
        guard !isEmpty else { return nil }
        let index = Self.fold(text)
        guard terms.allSatisfy({ index.contains($0) }) else { return nil }
        let words = index.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
        if terms.allSatisfy({ term in words.contains { $0 == term } }) { return .word }
        if terms.allSatisfy({ term in words.contains { $0.hasPrefix(term) } }) { return .prefix }
        // Keep short technical names at a word boundary. "3DLUT", "60FPS"
        // and "gamepad" remain searchable, but "LUT" in "resolution" and
        // "RAM" in "frame" should not suggest unavailable options.
        for term in terms where (2...3).contains(term.count) && term.allSatisfy({ $0.isASCII && $0.isLetter }) {
            let tokens = index.split { !$0.isASCII || !$0.isLetter }
            guard tokens.contains(where: { $0.hasPrefix(term) || $0.hasSuffix(term) }) else { return nil }
        }
        return .substring
    }
}

/// A shortcut opens the original setting, with a separate focus ID so Back
/// can distinguish the shortcut from the row inside its full category.
enum DeckGameShortcut: String, CaseIterable {
    case resolution, fps, framegen, upscaling, orientation, hud, touch
    case volume = "sound.volume"

    var id: String { "quick." + rawValue }
    var group: String {
        switch self {
        case .resolution, .fps, .framegen, .upscaling, .orientation: "display"
        case .hud, .touch: "controls"
        case .volume: "sound"
        }
    }
}

enum DeckGameTab: String, CaseIterable {
    case recommended, settings, manage
}

/// Only the dense Display and Controls categories need another level.
/// All other rows, including future engine additions, stay in their group.
enum DeckGameSubmenu: String, CaseIterable {
    case upscaling, effects, touchLayout, controller

    var id: String { "deck.options." + rawValue }
    var parent: String {
        switch self {
        case .upscaling, .effects: "display"
        case .touchLayout, .controller: "controls"
        }
    }
    var title: String { title(in: .current) }

    func title(in language: DeckLanguage) -> String {
        switch self {
        case .upscaling: deckText("超分", "Upscaling", in: language)
        case .effects: deckText("滤镜与实时调节", "Effects & Live Tuning", in: language)
        case .touchLayout: deckText("触控布局与外观", "Touch Layout & Appearance", in: language)
        case .controller: deckText("手柄兼容性", "Controller Compatibility", in: language)
        }
    }

    func contains(_ key: String) -> Bool {
        switch self {
        case .upscaling: key == "metalfx-upscale" || key.hasPrefix("bcd-fx-")
        case .effects: ["postfx-preset", "postfx-lut", "presentfx"].contains(key)
        case .touchLayout: ["opacity", "size", "controls.follow"].contains(key)
        case .controller: ["env.MADEIRA_PAD_MODE", "deckEarlyPad", "padauto", "sdl-no-rawinput"].contains(key)
        }
    }

    static func visible(in group: String, keys: [String]) -> [Self] {
        allCases.filter { $0.parent == group && keys.filter($0.contains).count > 1 }
    }

    static func priority(in group: String) -> [String] {
        switch group {
        case "display": ["resolution", "fps", "framegen", upscaling.id, "orientation", "scaling"]
        case upscaling.id: ["bcd-fx-mode", "metalfx-upscale"]
        case "controls": ["touch", "deckBar", "controller", "binds", "hud"]
        default: []
        }
    }
}

/// Each engine action has one home. Folders only appear when a second
/// level actually shortens the list for this game.
enum DeckGameFolder: String, CaseIterable {
    case launch, input, compatibility, files, management, support

    var id: String { "folder."+rawValue }
    var title: String { title(in: .current) }

    func title(in language: DeckLanguage) -> String {
        switch self {
        case .launch: deckText("启动", "Launch", in: language)
        case .input: deckText("扩展控制", "More Controls", in: language)
        case .compatibility: deckText("兼容性与调优", "Compatibility & Tuning", in: language)
        case .files: deckText("存档与文件", "Saves & Files", in: language)
        case .management: deckText("游戏库与版本", "Library & Versions", in: language)
        case .support: deckText("帮助与反馈", "Help & Feedback", in: language)
        }
    }
    var symbol: String {
        switch self {
        case .launch: "play.rectangle"
        case .input: "gamecontroller"
        case .compatibility: "cpu"
        case .files: "folder"
        case .management: "square.stack"
        case .support: "questionmark.circle"
        }
    }
    // Keep an optional short example beside the key that makes it true.
    // A preview must never suggest a feature this game does not expose.
    private var entries: [(key:String, example:String?)] {
        switch self {
        case .launch:
            [("group.launch",deckText("启动方式与参数", "Launch Method & Arguments")),("group.start",deckText("启动规则", "Launch Rules"))]
        case .input:
            [("group.aim",deckText("瞄准", "Aiming")),("group.gyro",deckText("陀螺仪", "Gyroscope")),("group.binds",deckText("手柄映射", "Controller Mapping")),
             ("group.turbo",deckText("连发与宏", "Turbo & Macros")),("group.radial",nil),("group.gestures",deckText("触控手势", "Touch Gestures")),
             ("group.pencil","Apple Pencil"),("group.touchlook",deckText("触控外观", "Touch Appearance"))]
        case .compatibility:
            [("group.direct3d","Direct3D"),("group.compat",nil),("group.windows","Windows"),
             ("group.components",nil),("group.fex",nil),("group.fixes",nil),("group.desktop",deckText("Wine 桌面", "Wine Desktop")),
             ("tuning",deckText("自动调优", "Auto-Tune")),("config",deckText("游戏配置", "Game Configuration"))]
        case .files:
            [("group.saveplace",nil),("group.savebackups",deckText("自动备份", "Automatic Backups")),("backup",deckText("导出存档", "Export Saves")),
             ("restore",nil),("group.location",nil),("repair",deckText("修复", "Repair")),("mods",deckText("模组", "Mods")),("workshop",deckText("创意工坊", "Workshop"))]
        case .management:
            [("group.library",nil),("group.steam","Steam"),("group.gog-galaxy","GOG Galaxy"),
             ("group.dlc","DLC"),("group.version",deckText("版本", "Version")),("group.desktopshortcuts",deckText("桌面快捷方式", "Desktop Shortcuts")),
             ("shortcut",deckText("添加到主屏幕", "Add to Home Screen")),("desktopShortcut",deckText("Windows 桌面", "Windows Desktop"))]
        case .support:
            [("group.help",deckText("本游戏帮助", "Game Help")),
             ("compatibility-reports",deckText("兼容性报告", "Compatibility Reports")),
             ("report",deckText("报告问题", "Report a Problem"))]
        }
    }
    var keys:[String] { entries.map(\.key) }

    func summary(of visible:[String], hasCover: Bool = false) -> String? {
        let examples = entries.compactMap { entry -> String? in
            guard visible.contains(entry.key) else { return nil }
            if entry.key == "group.library" && hasCover { return deckText("封面", "Cover") }
            return entry.example
        }.prefix(3)
        return examples.isEmpty ? nil : examples.joined(separator:deckText("、", ", "))
    }
}

struct DeckGameMenu {
    typealias Section = DeckMenuGroup<String>
    private let pages: [DeckGameTab: [Section]]
    let folders: [DeckGameFolder:[String]]

    var tabs: [DeckGameTab] { DeckGameTab.allCases.filter { !sections(in: $0).isEmpty } }
    func sections(in tab: DeckGameTab) -> [Section] { pages[tab] ?? [] }
    func visibleTab(_ tab: DeckGameTab) -> DeckGameTab {
        sections(in: tab).isEmpty ? tabs.first ?? tab : tab
    }

    func tab(for key: String) -> DeckGameTab? {
        let root = parent(of: key)?.id ?? key
        return tabs.first { tab in sections(in: tab).contains { $0.items.contains(root) } }
    }

    init(_ keys: [String], shortcuts: Set<DeckGameShortcut> = [], cloudUnavailable: Bool = false) {
        var available=Set(keys)
        func take(_ ordered:[String]) -> [String] {
            ordered.filter { available.remove($0) != nil }
        }
        var children:[DeckGameFolder:[String]]=[:]
        func group(_ folder:DeckGameFolder, including extra: [String] = []) -> [String] {
            let rows=take(folder.keys + extra)
            guard rows.count>1 else { return rows }
            children[folder]=rows
            return [folder.id]
        }
        let quick = DeckGameShortcut.allCases.filter {
            shortcuts.contains($0) && available.contains("group." + $0.group)
        }
        let picture = quick.filter { $0.group == "display" || $0 == .hud }.map(\.id)
        let play = quick.filter { $0 == .touch || $0 == .volume }.map(\.id)
        let playTitle = play.count == 2 ? deckText("操控与声音", "Controls & Sound")
            : quick.contains(.touch) ? deckText("操控", "Controls") : deckText("声音", "Sound")
        // An unsupported cloud page is informational only. Keep its status
        // with the other save tools instead of advertising it as a shortcut.
        let links = take(cloudUnavailable ? ["group.download"] : ["group.download", "cloud"])
        let linkTitle = links.count == 2 ? deckText("下载与存档", "Downloads & Saves")
            : links.first == "cloud" ? deckText("存档", "Saves") : deckText("下载", "Downloads")
        let basic = take(["group.display", "group.controls", "group.sound"]) + group(.launch)
        var advanced = group(.input) + group(.compatibility) + take(["recommended"])
        let manage = group(.files, including: ["cloud"]) + group(.management) + group(.support)
        let removal=take(["remove","deleteGameFiles"])
        // Keep new engine actions reachable, even before they have a category.
        advanced += take(keys)
        pages = [
            .recommended: [
                Section(deckText("画面与性能", "Display & Performance"), picture),
                Section(playTitle, play),
                Section(linkTitle, links)
            ],
            .settings: [
                Section(deckText("游戏设置", "Gameplay"), basic),
                Section(deckText("进阶设置", "Advanced"), advanced)
            ],
            .manage: [
                Section(deckText("管理与帮助", "Management & Help"), manage),
                Section(deckText("移除", "Remove"), removal)
            ]
        ].mapValues { $0.filter { !$0.items.isEmpty } }
        folders=children
    }

    func parent(of key:String) -> DeckGameFolder? {
        DeckGameFolder.allCases.first { folders[$0]?.contains(key) == true }
    }
}
