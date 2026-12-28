// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
#if !IDECK_PREVIEW || DECK_MAC_PREVIEW
import SwiftUI
import GameController

/// Only the game identity and display preferences span AppKit windows.
/// Each window owns its own input, menu, focus and confirmation state.
@MainActor final class DeckMacSessionInfo {
    let id: UInt32
    let title: String
    let mode: String
    let started = ProcessInfo.processInfo.systemUptime
    var bar: DeckPlayVisibility
    var setup: BCDHUDSetup
    private let key: String
    private let defaultLayout: BCDHUDLayout

    init(id: UInt32, title: String, mode: String, defaults: BCDHUDLayout) {
        self.id = id
        self.title = title
        self.mode = mode
        defaultLayout = defaults
        key = "GLaDiOS.mac.hud.v1.\(id)"
        bar = DeckPlayVisibility(override: DeckMacPad.barOverride(id))
        let saved = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(BCDHUDSetup.self, from: $0) }
        setup = saved ?? BCDHUDSetup(layout: defaults)
    }

    func saveHUD() {
        // Returning to the default with no manual positions should not pin
        // today's global choice forever, just as with the toolbar override.
        if setup == BCDHUDSetup(layout: defaultLayout) {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let bytes = try? JSONEncoder().encode(setup) {
            UserDefaults.standard.set(bytes, forKey: key)
        }
    }
}

/// Never call LibraryModel.begin, Windows exit handlers or desktop input
/// routing from a guest window. Reuse the session view and its focus model.
@MainActor final class DeckMacMenu: BCDSessionMenuSource {
    private weak var layout: DeckMacLayout?
    private let session: DeckMacSessionInfo?
    private weak var pad: GCExtendedGamepad?
    private var padTimer: Timer?
    private var keys = DeckMacMenuKeys()
    private var clock: Timer?
    private var readingLog = false
    private var lastSubtitle = ""
    private var lastQuit = false
    private var active = false
    private(set) var showsLog = false
    let log = BCDLogFeed()
    let hud: DeckMacHUD

    init(layout: DeckMacLayout) {
        self.layout = layout
        session = DeckMacSession.session
        hud = DeckMacHUD(layout: layout, session: session)
    }

    private var focused: Bool {
        active && layout?.touch.target?.window?.isKeyWindow == true && UIApplication.shared.applicationState == .active
    }
    private var canQuit: Bool { focused && layout?.touch.target?.canRequestQuit() == true }
    var title: String { session?.title ?? "Mac 游戏" }
    var subtitle: String {
        let elapsed = session.map { max(0, Int(ProcessInfo.processInfo.systemUptime - $0.started)) } ?? 0
        return "Mac 版 · " + (elapsed < 60 ? "游戏中" : BCDFormat.playtime(elapsed / 60))
    }
    let tabs = BCDSessionTab.allCases

    func activate(_ profile: GCExtendedGamepad?) {
        if !active {
            active = true
            layout?.showsBar = session?.bar.visible ?? true
            hud.resume()
            updateClock()
        }
        guard profile !== pad || (profile == nil && padTimer != nil) else { return }
        pad = profile
        keys = DeckMacMenuKeys()
        padTimer?.invalidate()
        padTimer = nil
        guard profile != nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let pad = self.pad else { timer.invalidate(); return }
                self.sample(pad)
            }
        }
        padTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func suspend() {
        active = false
        padTimer?.invalidate()
        padTimer = nil
        pad = nil
        clock?.invalidate()
        clock = nil
        hud.suspend()
    }

    private func sample(_ pad: GCExtendedGamepad) {
        guard let layout, focused, !layout.auxiliary, !layout.editing, !layout.tuning else {
            keys = DeckMacMenuKeys()
            return
        }
        let sample = GamepadSample.physical(pad)
        var bits = sample.buttons
        if layout.menu != nil {
            if sample.ly > 18_000 { bits |= 1 }
            if sample.ly < -18_000 { bits |= 2 }
            if sample.lx < -18_000 { bits |= 4 }
            if sample.lx > 18_000 { bits |= 8 }
        }
        guard let key = keys.sample(bits, time: ProcessInfo.processInfo.systemUptime,
                                   inMenu: layout.menu != nil || layout.movingHUD, shortcut: BCDChordSetting.mode.rawValue) else { return }
        if layout.movingHUD {
            if key == .menu || key == .back { hud.finishMoving() }
            return
        }
        if key == .menu && layout.menu == nil { open(controller: true); return }
        guard let menu = layout.menu else { return }
        switch key {
        case .menu: menu.commands.send(.menu)
        case .up: menu.commands.send(.up)
        case .down: menu.commands.send(.down)
        case .left: menu.commands.send(.left)
        case .right: menu.commands.send(.right)
        case .accept: menu.commands.send(.accept)
        case .back: menu.commands.send(.back)
        case .previous: menu.commands.send(.previousTab)
        case .next: menu.commands.send(.nextTab)
        }
    }

    func open(controller: Bool = false, tab: BCDSessionTab = .game, page: String? = nil) {
        guard let layout, focused, layout.menu == nil, !layout.editing, !layout.tuning,
              !layout.movingHUD, !layout.auxiliary else { return }
        layout.touch.keyboard?.resignFirstResponder()
        layout.touch.releaseButtons()
        guard focused else { return }
        layout.bar = .zero
        let menu = BCDSessionMenuModel(source: self, tab: tab, page: page)
        menu.openedWithPad = controller
        layout.menu = menu
        layout.syncInput()
        updateClock()
    }

    func close() {
        guard let layout else { return }
        layout.menu = nil
        layout.syncInput()
        if focused && !layout.touch.mappingPaused { layout.touch.target?.becomeFirstResponder() }
        updateClock()
    }

    func sections(_ tab: BCDSessionTab) -> [BCDMenuSection] {
        guard let layout else { return [] }
        switch tab {
        case .game:
            var actions: [BCDMenuRow] = [
                .init(id: "resume", title: "返回游戏", symbol: "play.fill", kind: .action(primary: true)),
                .init(id: "escape", title: "发送 Esc 键", detail: "打开游戏自己的暂停菜单，或取消当前操作。",
                      symbol: "escape", kind: .action())
            ]
            if let note = layout.serviceNote {
                actions.append(.init(id: "service", title: note, symbol: "info.circle", kind: .note(.warm)))
            }
            let quit = canQuit
                ? BCDMenuRow(id: "quit", title: "请求退出游戏", detail: "请先保存进度。游戏可能要求再次确认。",
                    symbol: "stop.circle", kind: .action(destructive: true),
                    confirm: .init(title: "请求退出这款游戏？",
                                   message: "未保存的进度可能丢失。游戏可以取消退出。退出后可能需要重新打开 GLaDiOS。",
                                   answers: [.init(id: "quit", title: "请求退出", destructive: true)]))
                : BCDMenuRow(id: "save", title: "请在游戏内保存并退出。退出后可能需要重新打开 GLaDiOS。",
                             symbol: "info.circle", kind: .note(.soft))
            return [.init(id: "game", rows: actions), .init(id: "quit", rows: [quit])]
        case .display:
            return hud.sections
        case .controls:
            var rows = [
                BCDMenuRow(id: "deckBar", title: "显示游戏悬浮栏", detail: DeckPlayVisibility.hint,
                           symbol: "line.3.horizontal", kind: .toggle(layout.showsBar)),
                BCDMenuRow(id: "pad", title: "显示虚拟手柄", symbol: "gamecontroller", kind: .toggle(layout.visible)),
                BCDMenuRow(id: "layout", title: "选择布局", symbol: "square.grid.2x2",
                           kind: .page("layout", value: layout.kind.rawValue)),
                BCDMenuRow(id: "edit", title: "编辑虚拟手柄", symbol: "slider.horizontal.3", kind: .action())
            ]
            if layout.items.contains(where: { $0.action.padName == "RS" }) {
                rows.append(.init(id: "stick", title: "右摇杆设置", symbol: "circle.dotted", kind: .action()))
            }
            rows.append(.init(id: "keyboard", title: "打开键盘", symbol: "keyboard", kind: .action()))
            let route = DeckMacSession.mapsGamepad ? "外接手柄映射为键鼠" : "由游戏直接读取外接手柄"
            return [.init(id: "controls", rows: rows),
                    .init(id: "input", rows: [.init(id: "native", title: route, detail: "可在游戏详情的「操控」中调整。",
                                                    symbol: "gamecontroller", kind: .note(.soft))])]
        case .tools:
            return [.init(id: "logs", rows: [
                .init(id: "log", title: "查看实时日志", symbol: "text.alignleft", kind: .page("log", value: nil)),
                .init(id: "showLog", title: "在游戏中显示日志", detail: "日志可能包含个人信息，分享画面前请先关闭。",
                      symbol: "rectangle.on.rectangle", kind: .toggle(showsLog))
            ]), .init(id: "help", rows: [
                .init(id: "help", title: "Mac 游戏运行帮助", symbol: "questionmark.circle", kind: .page("help", value: nil))
            ])]
        }
    }

    func page(_ id: String) -> BCDMenuPage? {
        switch id {
        case "log": return .init(id: id, title: "实时日志", kind: .log)
        case "layout":
            var rows = DeckLayoutKind.allCases.map { kind in
                BCDMenuRow(id: kind.storage, title: kind.rawValue, kind: .pick(selected: layout?.kind == kind))
            }
            if layout?.items.contains(where: { $0.action.padName == "RS" }) == true {
                rows.append(.init(id: "stick", title: "右摇杆设置", symbol: "circle.dotted", kind: .action()))
            }
            return .init(id: id, title: "选择布局", sections: [.init(id: id, rows: rows)])
        case "help":
            var notes = [BCDMenuRow]()
            if let service = layout?.serviceNote {
                notes.append(.init(id: "steam", title: service, kind: .note(.warm)))
            }
            notes.append(.init(id: "touch", title: "隐藏虚拟手柄即可直接点按游戏。完整手柄的左摇杆发送 WASD，右摇杆移动指针。",
                               kind: .note(.normal)))
            notes.append(.init(id: "bar", title: DeckPlayVisibility.hint, kind: .note(.soft)))
            notes.append(.init(id: "quit", title: "菜单不会暂停游戏。请先在游戏内保存，再退出。若停止响应，可从应用切换器关闭 GLaDiOS。",
                               kind: .note(.soft)))
            return .init(id: id, title: "Mac 游戏运行帮助", sections: [.init(id: id, rows: notes)])
        default: return nil
        }
    }

    func act(_ row: String) {
        guard let layout, focused else { return }
        switch row {
        case "resume": close()
        case "edit": layout.edit(); close()
        case "stick": layout.tuning = true; close()
        case "keyboard": close(); layout.touch.keyboard?.toggle()
        case "escape": close(); layout.touch.tapEscape()
        case "moveHUD": hud.beginMoving(); close()
        default: break
        }
    }

    func answer(_ row: String, _ answer: String) {
        guard row == "quit", answer == "quit", layout?.menu != nil, canQuit else { return }
        close()
        if canQuit { layout?.touch.target?.requestQuit() }
    }

    func toggle(_ row: String, _ on: Bool) {
        guard let layout, focused else { return }
        switch row {
        case "deckBar":
            guard let session else { return }
            session.bar.setVisible(on)
            layout.showsBar = on
            DeckMacPad.setBar(session.bar.override, for: session.id)
        case "pad": layout.setVisible(on)
        case "showLog":
            showsLog = on
            log.lines = on ? Array(logLines().suffix(20)) : []
            updateClock()
        default: break
        }
    }

    func choose(_ row: String, _ value: String) {
        guard focused else { return }
        if row == "layout", let kind = DeckLayoutKind.allCases.first(where: { $0.storage == value }) {
            layout?.choose(kind)
        }
        if row == "hud", let choice = BCDHUDLayout(rawValue: value) { hud.choose(choice) }
    }

    func slide(_ row: String, _ value: Double) {}
    func logLines() -> [BCDLogLine] {
        #if IDECK_PREVIEW
        [.init(id: 0, text: "Mac 版 · 游戏窗口已显示")]
        #else
        BCDLiveSessionLog.lines(120)
        #endif
    }
    func pageShown(_ id: String?) { readingLog = id == "log" }

    private func updateClock() {
        guard active && (layout?.menu != nil || showsLog) else {
            clock?.invalidate()
            clock = nil
            return
        }
        guard clock == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let layout = self.layout else { timer.invalidate(); return }
                if let menu = layout.menu {
                    let subtitle = self.subtitle
                    let quit = self.canQuit
                    if self.readingLog || self.lastSubtitle != subtitle || self.lastQuit != quit {
                        self.lastSubtitle = subtitle
                        self.lastQuit = quit
                        menu.changed()
                    }
                } else if self.showsLog {
                    let lines = Array(self.logLines().suffix(20))
                    if self.log.lines != lines { self.log.lines = lines }
                }
            }
        }
        clock = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}

struct DeckMacLiveLog: View {
    @ObservedObject var feed: BCDLogFeed
    let area: CGSize

    var body: some View {
        BCDLogStrip(feed: feed)
            .frame(width: min(area.width * 0.65, 460),
                   height: min(area.height * 0.30, CGFloat(max(2, feed.lines.count)) * 13 + 24))
    }
}
#endif
