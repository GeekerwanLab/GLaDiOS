// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Foundation

extension BCDConfirm {
    /// The initial upload can close the app. Replacing an existing cloud
    /// copy still has its own, separate confirmation in the session source.
    static var deckUploadAndClose: Self {
        Self(title: deckText("上传存档并关闭 GLaDiOS？", "Upload saves and close GLaDiOS?"),
             message: deckText("请先在游戏中保存。开始上传时，本次会话中的 Steam 将退出登录。上传成功后 GLaDiOS 会关闭，未保存的进度会丢失。",
                               "Save your progress first. Steam signs out of this session when the upload starts. GLaDiOS closes after a successful upload and any unsaved progress is lost."),
             answers: [.init(id: "upload", title: deckText("上传并关闭", "Upload and Close"), destructive: true)])
    }
}

/// Presentation only. Rows and their enabled states, current values and
/// confirmations always come from the session that is running now.
enum DeckSessionFolder: String, CaseIterable {
    case session, picture, shortcuts, controller, input, touch, diagnostics

    var id: String { "deck.folder." + rawValue }

    var title: String {
        switch self {
        case .session: deckText("窗口、任务与配置", "Windows, Tasks & Profiles")
        case .picture: deckText("画面调节与滤镜", "Picture & Effects")
        case .shortcuts: deckText("菜单快捷键与手势说明", "Menu Shortcuts & Gesture Help")
        case .controller: deckText("手柄兼容性与玩家", "Controller Support & Players")
        case .input: deckText("瞄准、连发与轮盘", "Aiming, Turbo & Radial Menu")
        case .touch: deckText("手势与触控外观", "Gestures & Touch Appearance")
        case .diagnostics: deckText("高级诊断", "Advanced Diagnostics")
        }
    }

    private var symbol: String {
        switch self {
        case .session: "macwindow.on.rectangle"
        case .picture: "camera.filters"
        case .shortcuts: "list.bullet.rectangle"
        case .controller: "person.2.fill"
        case .input: "scope"
        case .touch: "hand.draw"
        case .diagnostics: "stethoscope"
        }
    }

    func link(detail: String?) -> BCDMenuRow {
        BCDMenuRow(id: id, title: title, detail: detail, symbol: symbol, kind: .page(id, value: nil))
    }

    static func find(_ id: String) -> Self? { allCases.first { $0.id == id } }

    static func owner(tab: BCDSessionTab, section: String, row: String) -> Self? {
        switch (tab, section) {
        case (.game, "mm.session") where row == "mm.windows" || row == "mm.tasks": .session
        case (.game, "mm.profile"): .session
        case (.display, "mm.picture") where row != "mm.turn": .picture
        case (.display, "mm.postfx"): .picture
        case (.controls, "mm.menu"): .shortcuts
        case (.controls, "players"): .controller
        case (.controls, "controller") where row == "pad.api" || row.hasPrefix("pad.api."): .controller
        case (.controls, "aim"), (.controls, "gyro"), (.controls, "turbo"), (.controls, "radial"): .input
        case (.controls, "gestures"), (.controls, "touchlook"), (.controls, "pencil"),
             (.controls, "mm.touchfeel"): .touch
        case (.tools, "diagnostics"): .diagnostics
        case (.tools, "log") where row == "mm.dbg": .diagnostics
        default: nil
        }
    }
}

/// Building every live display section also enumerates LUT files and queries
/// the renderer. Only ask for the frame selector on the first tab.
@MainActor protocol DeckSessionFrameRate {
    var deckRateSection: BCDMenuSection { get }
}

/// Reading this flag must not build the touch editor or query controllers.
@MainActor protocol DeckSessionToolbar {
    var deckBarHidden: Bool { get }
}

@MainActor
struct DeckSessionDirectory {
    let source: BCDSessionMenuSource
    let tab: BCDSessionTab

    private var rate: BCDMenuRow? {
        let section = (source as? DeckSessionFrameRate)?.deckRateSection
            ?? source.sections(.display).first { $0.id == "fps" }
        return section?.rows.first { $0.id == "fps" }
    }

    func page(_ id: String) -> BCDMenuPage? {
        guard let folder = DeckSessionFolder.find(id) else { return source.page(id) }
        let contents = sections(in: folder)
        guard !contents.isEmpty else { return nil }
        return BCDMenuPage(id: id, title: folder.title, sections: contents)
    }

    // Keep the full key reference in Gesture Help. These rows share their
    // limited space with the action and current state on landscape phones.
    private func summary(_ original: BCDMenuRow, section: String) -> BCDMenuRow {
        var row = original
        switch (tab, section, row.id) {
        case (.game, "quick", "keyboard"):
            row.detail = deckText("输入文字，使用方向键和 F1–F12", "Type text or use arrows and F1–F12")
        case (.game, "quick", "keybar"):
            row.detail = deckText("可拖动的 Esc、Alt+Tab 和组合键", "A movable bar for Esc, Alt+Tab and shortcuts")
        case (.controls, _, "deckBar"):
            row.detail = deckText("隐藏后，在顶部双指按住半秒，或按 Back + Start。",
                                  "If hidden, hold two fingers at the top for ½ second or press Back + Start.")
        default: break
        }
        return row
    }

    func sections(in folder: DeckSessionFolder? = nil) -> [BCDMenuSection] {
        var available = Set<DeckSessionFolder>()
        var details: [DeckSessionFolder: String] = [:]
        var result: [BCDMenuSection] = []
        for var section in source.sections(tab) {
            let key = section.id
            section.rows = section.rows.compactMap { row in
                let owner = DeckSessionFolder.owner(tab: tab, section: key, row: row.id)
                if let owner {
                    available.insert(owner)
                    if key == "gyro" { details[owner] = deckText("陀螺仪设置", "Gyroscope settings") }
                    if row.id == "pad.api" { details[owner] = deckText("手柄接口与输入模式", "Controller API and input mode") }
                    if row.id == "mm.touchmouse" { details[owner] = deckText("触控鼠标、振动与外观", "Touch mouse, rumble and appearance") }
                }
                guard owner == folder else { return nil }
                return summary(row, section: key)
            }
            guard !section.rows.isEmpty else { continue }
            // The custom touch editor can be several screens tall.
            if tab == .controls && key == "deckBar" { result.insert(section, at: 0) }
            else { result.append(section) }
        }
        guard folder == nil else { return result }

        if tab == .game, source.tabs.contains(.controls),
           (source as? DeckSessionToolbar)?.deckBarHidden == true {
            let restore = BCDMenuRow(id: "deckBar", title: deckText("显示游戏悬浮栏", "Show Floating Bar"),
                                     symbol: "line.3.horizontal", kind: .toggle(false))
            let position = result.firstIndex { $0.id == "quick" || $0.id == "quit" } ?? result.endIndex
            result.insert(BCDMenuSection(id: "deck.restore", rows: [restore]), at: position)
        }
        // Share the live rate selector with Display, including the limits
        // actually supported by this device. No cached choices or extra writes.
        if tab == .game, source.tabs.contains(.display),
           !result.contains(where: { $0.rows.contains(where: { $0.id == "fps" }) }), let rate {
            let position = result.firstIndex { ["mm.session", "cloud", "quit"].contains($0.id) } ?? result.endIndex
            result.insert(BCDMenuSection(id: "deck.rate", rows: [rate]), at: position)
        }
        if available.remove(.shortcuts) != nil {
            let link = DeckSessionFolder.shortcuts.link(detail: nil)
            if let i = result.firstIndex(where: { $0.id == "deckBar" }) {
                result[i].rows.append(link)
            } else {
                result.insert(BCDMenuSection(id: "deck.shortcuts", rows: [link]), at: 0)
            }
        }
        let links = DeckSessionFolder.allCases.filter(available.contains).map { $0.link(detail: details[$0]) }
        if !links.isEmpty {
            let position = result.firstIndex { $0.id == "quit" || $0.id == "pointer" || $0.id == "mm.picture" } ?? result.endIndex
            result.insert(BCDMenuSection(id: "deck.folders", rows: links), at: position)
        }
        return result
    }
}
