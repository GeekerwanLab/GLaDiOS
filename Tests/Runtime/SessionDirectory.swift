// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
// check.sh supplies the engine's real menu types and FPS selector.
import Foundation

enum ProMotionIntent {
    static let has30Cap = true
    static let has40Cap = false
}

enum BCDLiveMenuWords {
    static func fps(_ mode: Int) -> String { String(mode) }
}

@MainActor final class MenuFixture: BCDSessionMenuSource, DeckSessionFrameRate, DeckSessionToolbar {
    var deckBarHidden = false
    var controlsReads = 0
    let title = "Fixture", subtitle = ""
    var tabs = BCDSessionTab.allCases
    var fpsMode = 1
    var model: MenuFixture { self }
    var displayReads = 0
    var extra = true

    func sections(_ tab: BCDSessionTab) -> [BCDMenuSection] {
        func group(_ name: String, _ ids: String...) -> BCDMenuSection {
            BCDMenuSection(id: name, rows: ids.map { BCDMenuRow(id: $0, title: $0, kind: .toggle(false)) })
        }
        switch tab {
        case .game:
            return [group("resume", "resume"), group("mm.session", "pause", "mm.windows", "mm.tasks"),
                    group("mm.profile", "profile"), group("cloud", "sync"), group("quit", "quit")]
        case .display:
            displayReads += 1
            return [deckRateSection, group("mm.picture", "mm.filter", "mm.turn", "mm.flip"),
                    group("mm.postfx", "lut"), group("future", "unknown")]
        case .controls:
            controlsReads += 1
            return [group("touch", "pad"), group("deckBar", "deckBar"), group("gyro", "gyro.aim"), group("turbo", "turbo"),
                    group("controller", "pad.mode", "binds", "pad.api", "pad.api.status", "pad.api.note"),
                    group("players", "in.players"), group("mm.touchfeel", "mm.touchmouse"),
                    group("mm.menu", "mm.chord", "mm.gest"), group("pointer", "speed")]
        case .tools:
            return extra ? [group("log", "log", "mm.dbg", "share"), group("diagnostics", "capture")] : [group("log", "log")]
        }
    }

    func page(_ id: String) -> BCDMenuPage? { BCDMenuPage(id: id, title: id) }
    func logLines() -> [BCDLogLine] { [] }
    func act(_ row: String) { fatalError() }
    func toggle(_ row: String, _ on: Bool) { fatalError() }
    func choose(_ row: String, _ value: String) { fatalError() }
    func slide(_ row: String, _ value: Double) { fatalError() }
    func answer(_ row: String, _ answer: String) { fatalError() }
    func pageShown(_ id: String?) { fatalError() }
    func close() { fatalError() }
}

@main @MainActor enum SessionDirectoryCheck {
    static func main() {
        let source = MenuFixture()
        func menu(_ tab: BCDSessionTab) -> DeckSessionDirectory { .init(source: source, tab: tab) }
        func ids(_ tab: BCDSessionTab, _ folder: DeckSessionFolder? = nil) -> [String] {
            menu(tab).sections(in: folder).flatMap { $0.rows.map(\.id) }
        }
        let quick = menu(.game)
        let question = BCDConfirm.deckUploadAndClose
        precondition(question.answers.map(\.id) == ["upload"] && question.answers.first?.destructive == true)
        precondition(question.message.contains("Steam") && question.title.contains("GLaDiOS"))
        precondition(ids(.game) == ["resume", "fps", "pause", "sync", "deck.folder.session", "quit"])
        precondition(ids(.game, .session) == ["mm.windows", "mm.tasks", "profile"])
        func rate() -> [String] {
            let row = quick.sections().flatMap(\.rows).first { $0.id == "fps" }
            guard case .choice(let choices, let selected) = row?.kind else { fatalError("Missing live rate") }
            precondition(selected == String(source.fpsMode))
            return choices.map(\.id)
        }
        precondition(rate() == ["3", "1", "0", "2"])
        source.fpsMode = 4
        precondition(rate() == ["3", "4", "1", "0", "2"])
        source.deckBarHidden = true
        precondition(ids(.game).contains("deckBar") && source.controlsReads == 0)
        source.tabs = [.game]
        precondition(!ids(.game).contains("deckBar"))
        precondition(!ids(.game).contains("fps") && source.displayReads == 0)
        source.tabs = BCDSessionTab.allCases
        precondition(ids(.display) == ["fps", "deck.folder.picture", "mm.turn", "unknown"])
        precondition(ids(.display, .picture) == ["mm.filter", "mm.flip", "lut"])
        precondition(ids(.controls) == ["deckBar", "deck.folder.shortcuts", "pad", "pad.mode", "binds",
                                        "deck.folder.controller", "deck.folder.input", "deck.folder.touch", "speed"])
        precondition(ids(.controls, .shortcuts) == ["mm.chord", "mm.gest"])
        precondition(ids(.controls, .controller) == ["pad.api", "pad.api.status", "pad.api.note", "in.players"])
        precondition(ids(.controls, .input) == ["gyro.aim", "turbo"])
        precondition(ids(.controls, .touch) == ["mm.touchmouse"])
        let links = menu(.controls).sections().flatMap(\.rows).filter { DeckSessionFolder.find($0.id) != nil }
        precondition(links.count == 4 && links.dropFirst().allSatisfy { $0.detail?.isEmpty == false })
        precondition(ids(.tools) == ["log", "share", "deck.folder.diagnostics"])
        precondition(menu(.tools).page("log")?.id == "log")
        let folder = DeckSessionFolder.diagnostics
        precondition(menu(.tools).page(folder.id)?.sections.flatMap(\.rows).map(\.id) == ["mm.dbg", "capture"])
        source.extra = false
        precondition(ids(.tools) == ["log"] && menu(.tools).page(folder.id) == nil)
        print("Session menu folders and live frame-rate choices passed")
    }
}
