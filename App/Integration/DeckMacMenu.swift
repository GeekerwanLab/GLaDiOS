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

/// Per window. Freeze the lines the player actually saw, even if more
/// entries arrived between the last refresh and the button press.
@MainActor private struct DeckMacLogPage {
    private var shown = false
    private var displayed = [BCDLogLine]()
    private(set) var paused = false
    var needsRefresh: Bool { shown && !paused }

    mutating func show(_ id: String?) {
        if id == "log" { shown = true }
        else { self = Self() }
    }

    mutating func pause(_ on: Bool) {
        if shown { paused = on }
    }

    mutating func lines() -> [BCDLogLine] {
        // SwiftUI reads the first frame before reporting the page change.
        if !paused { displayed = Self.current() }
        return displayed
    }

    static func current() -> [BCDLogLine] {
        #if IDECK_PREVIEW
        [.init(id: 0, text: deckText("Mac 版 · 游戏窗口已显示", "Mac · Game window opened"))]
        #else
        BCDLiveSessionLog.lines(120)
        #endif
    }
}

/// Never call LibraryModel.begin, Windows exit handlers or desktop input
/// routing from a guest window. Reuse the session view and its focus model.
@MainActor final class DeckMacMenu: BCDSessionMenuSource, DeckSessionToolbar {
    var deckBarHidden: Bool { layout?.showsBar == false }
    private weak var layout: DeckMacLayout?
    private let session: DeckMacSessionInfo?
    private weak var pad: GCExtendedGamepad?
    private var padTimer: Timer?
    private var keys = DeckMacMenuKeys()
    private var clock: Timer?
    private var logPage = DeckMacLogPage()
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
    var title: String { session?.title ?? deckText("Mac 游戏", "Mac Game") }
    var subtitle: String {
        let elapsed = session.map { max(0, Int(ProcessInfo.processInfo.systemUptime - $0.started)) } ?? 0
        let status = elapsed < 60 ? deckText("游戏中", "Playing") : BCDFormat.playtime(elapsed / 60)
        return deckText("Mac 版 · \(status)", "Mac · \(status)")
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
        guard let layout, focused, !layout.auxiliary, !layout.editing, layout.tuning == nil else {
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
        guard let layout, focused, layout.menu == nil, !layout.editing, layout.tuning == nil,
              !layout.movingHUD, !layout.auxiliary else { return }
        layout.touch.keyboard?.resignFirstResponder()
        layout.touch.releaseButtons()
        guard focused else { return }
        layout.bar = .zero
        let menu = BCDSessionMenuModel(source: self, tab: tab, page: page)
        menu.openedWithPad = controller
        menu.custom["pointer"] = { [weak layout] in
            guard let layout else { return AnyView(EmptyView()) }
            return AnyView(DeckPointerDisclosure(prefix: "menu.touch", controller: layout.touch.hasController,
                                                 allowed: true, preferences: layout.pointer, windows: false) {
                guard layout.touch.hasController else { return }
                layout.setVisible(false)
                layout.menu?.changed()
            })
        }
        menu.custom["race"] = { [weak layout] in
            guard let layout else { return AnyView(EmptyView()) }
            return AnyView(DeckRaceDisclosure(prefix: "menu.touch", preferences: layout.racing) {
                layout.setVisible(true)
                if layout.driving { layout.menu?.changed() }
            })
        }
        layout.menu = menu
        layout.syncInput()
        updateClock()
    }

    func close() {
        pageShown(nil)
        guard let layout else { return }
        layout.menu = nil
        layout.syncInput()
        if focused && !layout.touch.mappingPaused { layout.touch.target?.becomeFirstResponder() }
        updateClock()
    }

    private var pointerRow: BCDMenuRow {
        .init(id: "pointer", title: deckText("触控方案", "Touch Profiles"), kind: .custom("pointer"))
    }

    private var keyboardRow: BCDMenuRow {
        .init(id: "keyboard", title: deckText("打开键盘", "Show Keyboard"), symbol: "keyboard", kind: .action())
    }

    private var raceRow: BCDMenuRow {
        .init(id: "race", title: deckText("赛车方向盘", "Racing Wheel"), kind: .custom("race"))
    }

    func sections(_ tab: BCDSessionTab) -> [BCDMenuSection] {
        guard let layout else { return [] }
        switch tab {
        case .game:
            var actions: [BCDMenuRow] = [
                .init(id: "resume", title: deckText("返回游戏", "Resume Game"), symbol: "play.fill", kind: .action(primary: true)),
                .init(id: "escape", title: deckText("发送 Esc 键", "Send Esc"),
                      detail: deckText("打开游戏自己的暂停菜单，或取消当前操作。", "Open the game’s pause menu or cancel the current action."),
                      symbol: "escape", kind: .action()),
                keyboardRow
            ]
            if let note = layout.serviceNote {
                actions.append(.init(id: "service", title: note, symbol: "info.circle", kind: .note(.warm)))
            }
            let quit = canQuit
                ? BCDMenuRow(id: "quit", title: deckText("请求退出游戏", "Request Quit"),
                    detail: deckText("请先保存进度。游戏可能要求再次确认。", "Save first. The game may ask you to confirm again."),
                    symbol: "stop.circle", kind: .action(destructive: true),
                    confirm: .init(title: deckText("请求退出这款游戏？", "Ask this game to quit?"),
                                   message: deckText("未保存的进度可能丢失。游戏可以取消退出。退出后可能需要重新打开 GLaDiOS。", "Unsaved progress may be lost. The game can decline the request. You may need to reopen GLaDiOS after quitting."),
                                   answers: [.init(id: "quit", title: deckText("请求退出", "Request Quit"), destructive: true)]))
                : BCDMenuRow(id: "save", title: deckText("请在游戏内保存并退出。退出后可能需要重新打开 GLaDiOS。", "Save and quit in the game. You may need to reopen GLaDiOS afterward."),
                             symbol: "info.circle", kind: .note(.soft))
            return [.init(id: "game", rows: actions), .init(id: "quit", rows: [quit])]
        case .display:
            return hud.sections
        case .controls:
            var rows = [
                BCDMenuRow(id: "deckBar", title: deckText("显示游戏悬浮栏", "Show Floating Bar"), detail: DeckPlayVisibility.hint,
                           symbol: "line.3.horizontal", kind: .toggle(layout.showsBar)),
                BCDMenuRow(id: "pad", title: deckText("显示虚拟手柄", "Show Virtual Controller"), symbol: "gamecontroller", kind: .toggle(layout.visible)),
                pointerRow,
                BCDMenuRow(id: "layout", title: deckText("选择布局", "Choose Layout"), symbol: "square.grid.2x2",
                           kind: .page("layout", value: layout.kind.title)),
                raceRow,
                BCDMenuRow(id: "edit", title: deckText("编辑虚拟手柄", "Edit Virtual Controller"), symbol: "slider.horizontal.3", kind: .action())
            ]
            if !layout.driving, layout.items.contains(where: { $0.action.padName == "RS" }) {
                rows.append(.init(id: "stick", title: deckText("右摇杆设置", "Right Stick Settings"), symbol: "circle.dotted", kind: .action()))
            }
            rows.append(keyboardRow)
            let route: String
            switch DeckMacSession.padRoute {
            case .xbox: route = deckText("Xbox 手柄输入", "Xbox Controller Input")
            case .keyboard: route = deckText("手柄映射为键鼠", "Controller Mapped to Keyboard and Mouse")
            case .native: route = deckText("由游戏直接读取外接手柄", "Native Controller Input")
            }
            return [.init(id: "controls", rows: rows),
                    .init(id: "input", rows: [.init(id: "native", title: route,
                                                    detail: deckText("可在「游戏选项 › 设置 › 操控」中调整。", "Change this in Game Options › Settings › Controls."),
                                                    symbol: "gamecontroller", kind: .note(.soft))])]
        case .tools:
            return [.init(id: "help", rows: [
                .init(id: "help", title: deckText("Mac 游戏运行帮助", "Mac Game Help"), symbol: "questionmark.circle", kind: .page("help", value: nil))
            ]), .init(id: "logs", rows: [
                .init(id: "log", title: deckText("查看实时日志", "View Live Log"), symbol: "text.alignleft", kind: .page("log", value: nil)),
                .init(id: "showLog", title: deckText("在游戏中显示日志", "Show Log in Game"),
                      detail: deckText("日志可能包含个人信息，分享画面前请先关闭。",
                                       "Logs may contain personal information. Hide them before sharing your screen."),
                      symbol: "rectangle.on.rectangle", kind: .toggle(showsLog))
            ])]
        }
    }

    func page(_ id: String) -> BCDMenuPage? {
        switch id {
        case "log":
            let pause = BCDMenuRow(id: "pauseLog", title: deckText("暂停日志显示", "Pause Log View"),
                detail: deckText("游戏和日志记录会继续。关闭此开关即可查看最新日志。",
                                 "The game and logging continue. Turn this off to see the latest entries."),
                kind: .toggle(logPage.paused))
            return .init(id: id, title: deckText("实时日志", "Live Log"), kind: .log,
                         sections: [.init(id: id, rows: [pause])])
        case "layout":
            var rows = DeckLayoutKind.allCases.map { kind in
                BCDMenuRow(id: kind.storage, title: kind.title, kind: .pick(selected: layout?.kind == kind))
            }
            rows.append(pointerRow)
            rows.append(raceRow)
            if layout?.driving != true, layout?.items.contains(where: { $0.action.padName == "RS" }) == true {
                rows.append(.init(id: "stick", title: deckText("右摇杆设置", "Right Stick Settings"), symbol: "circle.dotted", kind: .action()))
            }
            return .init(id: id, title: deckText("选择布局", "Choose Layout"), sections: [.init(id: id, rows: rows)])
        case "help":
            var notes = [BCDMenuRow]()
            if let service = layout?.serviceNote {
                notes.append(.init(id: "steam", title: service, kind: .note(.warm)))
            }
            let controls: String
            if let layout, layout.showsBar && layout.offersTouchSwitch {
                controls = layout.touchSwitchHelp
            } else {
                controls = deckText("在「操控」里切换「显示虚拟手柄」，可显示或隐藏按键。",
                                    "Use Show Virtual Controller under Controls to show or hide the buttons.")
            }
            notes.append(.init(id: "touch", title: controls, kind: .note(.normal)))
            notes.append(.init(id: "sticks", title: DeckMacSession.controllerHelp, kind: .note(.normal)))
            if let profile = layout?.pointer.profile, profile.style != .standard {
                notes.append(.init(id: "profile", title: profile.style.title, symbol: "hand.tap", kind: .note(.normal)))
                for (index, binding) in profile.gestureHelp.enumerated() {
                    notes.append(.init(id: "gesture.\(index)", title: binding, kind: .note(.normal)))
                }
            }
            notes.append(.init(id: "pointer", title: deckText("从「操控」或悬浮栏的四格图标打开「触控方案」，可试用和更改手势。",
                                 "Open Touch Profiles under Controls or tap the grid icon on the floating bar to practice and customize gestures."),
                               kind: .note(.soft)))
            notes.append(.init(id: "bar", title: DeckPlayVisibility.hint, kind: .note(.soft)))
            notes.append(.init(id: "quit", title: deckText("菜单不会暂停游戏。请先在游戏内保存，再退出。若停止响应，可从应用切换器关闭 GLaDiOS。", "This menu doesn’t pause the game. Save in the game before quitting. If the game stops responding, close GLaDiOS in the app switcher."),
                               kind: .note(.soft)))
            return .init(id: id, title: deckText("Mac 游戏运行帮助", "Mac Game Help"), sections: [.init(id: id, rows: notes)])
        default: return nil
        }
    }

    func act(_ row: String) {
        guard let layout, focused else { return }
        switch row {
        case "resume": close()
        case "edit": layout.edit(); close()
        case "stick": layout.tuning = .stick; close()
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
        case "deckMacSpatial": hud.chooseSpatial(on)
        case "pad": layout.setVisible(on)
        case "pauseLog": logPage.pause(on)
        case "showLog":
            showsLog = on
            log.lines = on ? Array(DeckMacLogPage.current().suffix(20)) : []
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
    func logLines() -> [BCDLogLine] { logPage.lines() }
    func pageShown(_ id: String?) { logPage.show(id) }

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
                    if self.logPage.needsRefresh || self.lastSubtitle != subtitle || self.lastQuit != quit {
                        self.lastSubtitle = subtitle
                        self.lastQuit = quit
                        menu.changed()
                    }
                } else if self.showsLog {
                    let lines = Array(DeckMacLogPage.current().suffix(20))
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
