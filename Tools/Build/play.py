# SPDX-License-Identifier: GPL-3.0-only
"""Install the GLaDiOS game overlay without replacing session or input services."""


def integrate(read, files, replace, section):
    cloud_launch(replace, section)
    # The row types and the shared controls still serve other native screens.
    section('BCDInGameMenu', '// The in-game menu:', '// MARK: - Small controls',
            '// Session UI lives in GLaDiOS/App/Views/DeckSessionMenu.swift.\n\n')
    session = 'BCDSession'
    replace(session, '    var initialTab: BCDSessionTab',
            '    var openedWithPad = false\n    var initialTab: BCDSessionTab')
    section(session, '                    // The top right corner,', '                if let menu = hud.menu',
            '''                    DeckPlayLive(viewport: geo.size, insets: insets, report: {
                        menuButton = ($0, geo.size)
                        actions.menuButtonFrame($0)
                    }, menu: actions.openMenu)
                    .opacity(hud.menu == nil ? 1 : 0)
                    .allowsHitTesting(hud.menu == nil)
                    .accessibilityHidden(hud.menu != nil)
                }
''')
    section(session, '/// A part a finger can move,', '/// The live log over the game:', '')
    replace(session, 'BCDInGameMenu(model: menu, insets: insets)\n                        .transition(.opacity)',
            '''BCDInGameMenu(model: menu, insets: insets)
                        .transition(reduceMotion ? .opacity : .move(edge: geo.size.width < 660 && geo.size.height > geo.size.width ? .bottom : .leading).combined(with: .opacity))''')
    replace(session, '    @ObservedObject var hud: BCDSessionHUDModel',
            r'''    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var hud: BCDSessionHUDModel''')
    live = 'BCDSessionLive'
    replace(live, '    private var menuSource: BCDLibraryMenuSource?',
            '    private var menuSource: BCDLibraryMenuSource?\n    private var fromPad = false')
    replace(live, '        let menu = BCDSessionMenuModel(source: source)',
            '''        let menu = BCDSessionMenuModel(source: source)
        menu.openedWithPad = fromPad
        fromPad = false''')
    replace(live, '            if model.menu { model.menu = false } else { model.showMenu() }',
            '''            fromPad = !model.menu
            if model.menu { model.menu = false } else { model.showMenu() }''')
    replace(live, '    func openMenu() { model.showMenu() }',
            '    func openMenu() { fromPad = false; model.showMenu() }')
    # A stuck Steam client can stop posting events before its own timeout.
    # Expose the existing graceful quit path, never interrupt an installer,
    # a sign-in prompt, licence checks or a game that has already started.
    start = 'BCDStartingScreen'
    # The library's restart alert can be behind the full-screen Windows
    # session. Mirror the existing install-only deadline on the visible screen.
    section('DockInstallers', '    static func closingCountdown(now: Date = Date()) -> String {',
            "    /// madeira-bcd: the game's lines a session",
            r'''    private static var deckEAProgress = DeckEAInstallProgress()
    private(set) static var waitingForEA = false
    static func resetInstallProgress() {
        deckEAProgress = DeckEAInstallProgress()
        waitingForEA = false
        finishedAt = nil
    }
    static func pendingUpdate(_ results: DockInstallScripts.Results, drive: URL, now: Date) -> String? {
        if installsOnly, runsEAAppInstaller, results.ended,
           sessionPrograms.enumerated().contains(where: { index, process in
               DockInstallScripts.isEAAppInstaller(process.executable) &&
               results.exits[index + 1].map(DockInstallScripts.Results.succeeded) == true
           }) {
            let message = deckEAProgress.pending(drive: drive, now: now, finishedAt: &finishedAt)
            waitingForEA = message != nil
            return message
        }
        if finishedAt == nil { finishedAt = now }
        return nil
    }
    static func restartDue(now: Date = Date()) -> Bool {
        guard installsOnly, let done = finishedAt else { return false }
        return now.timeIntervalSince(done) >= Double(restartOfferDelay)
    }
    // A restart alert may outlive its offer. Only a successful EA bootstrap
    // starts monitoring. An ended session still needs its ordinary restart.
    static func canCloseForRestart(drive: URL, running: @autoclosure () -> Bool, now: Date = Date()) -> Bool {
        guard installsOnly, deckEAProgress.isMonitoring, running() else { return true }
        waitingForEA = deckEAProgress.pending(drive: systemDrive(drive), now: now,
                                             finishedAt: &finishedAt, confirming: true) != nil
        if waitingForEA { allSucceeded = false }
        return restartDue(now: now)
    }
    static func closingCountdown(now: Date = Date()) -> String {
        guard let done = finishedAt, installsOnly else { return closingWords }
        if restartDue(now: now) { return "安装流程已结束。请关闭并重新打开 GLaDiOS，再启动游戏。" }
        let left = restartOfferDelay - Int(max(0, now.timeIntervalSince(done)))
        return deckText("GLaDiOS 正在保存安装配置。若本次会话没有自动结束，\(left) 秒后可手动关闭 GLaDiOS。",
                        "GLaDiOS is saving setup settings. If this session doesn’t end automatically, you can close GLaDiOS in \(left) second\(left == 1 ? "" : "s").")
    }
''')
    replace('DockInstallers',
            '    nonisolated static let closingWords = "This session is closing now. Wait until BCD asks you to restart it."',
            '    nonisolated static let closingWords = "正在结束本次安装，请等待 GLaDiOS 提示重启。"')
    replace('DockInstallers', 'note = nil; finishedAt = nil; logged = []',
            'note = nil; resetInstallProgress(); logged = []')
    replace('DockInstallers', '            finishedAt = Date()\n', '')
    replace('DockInstallers', '        allSucceeded = total > 0 && succeeded == total',
            '''        if let update = pendingUpdate(results, drive: systemDrive(drive), now: now) {
            allSucceeded = false
            return update + failures
        }
        allSucceeded = total > 0 && succeeded == total''')
    replace('DockInstallers', '    static func restartNotice(_ ended: String?) -> String {',
            '''    static func restartNotice(_ ended: String?) -> String {
        if waitingForEA {
            return "本次安装会话已结束，暂时无法确认 EA app 更新完成。请重开 GLaDiOS 检查。如果无法启动，可在游戏详情的「首次安装」中选择下次重新运行。"
        }''')
    replace('DockInstallers', r'return "Done with the one-time installs: \(succeeded) of \(total) succeeded." + failures',
            r'return "首次安装共 \(total) 项，成功 \(succeeded) 项。" + failures')
    replace('MadeiraDockModel', '''if DockInstallers.installsOnly, running, !offered, let finished = DockInstallers.finishedAt,
                   Date().timeIntervalSince(finished) >= Double(DockInstallers.restartOfferDelay) {''',
            '''if offered, DockInstallers.waitingForEA {
                    offered = false
                    LibraryModel.shared.restartNotice = nil
                }
                if running, !offered, DockInstallers.restartDue() {''')
    replace('MadeiraDockModel', 'let ended = DockInstallers.poll(drive: MadeiraDock.drive) ?? "已完成首次安装。"',
            '''let ended = DockInstallers.poll(drive: MadeiraDock.drive) ?? "已完成首次安装。"
                    guard DockInstallers.restartDue() else { offered = false; continue }''')
    replace('MadeiraDockModel', 'the session still runs 45 s after the installs ended (a program they started); the restart is offered now',
            'the installer session is ready for a restart')
    # The Mac launch owns its own cancellation, with no Windows session.
    replace(start, '    var canSkip = false', '''    var canSkip = false
    var preparationButton: String?
    var stepProgress: Double?
    var stepTitle: String?''')
    replace(start, 'return min(1, (Double(index) + 0.5) / Double(steps.count))',
            'return min(1, (Double(index) + (stepProgress ?? 0.5)) / Double(steps.count))')
    replace(start, '            if info.canSkip { pill("Skip"',
            '''            if let button = info.preparationButton {
                pill(button, info.failure == nil ? "xmark.circle" : "chevron.backward",
                     primary: info.failure != nil) { act(.close) }
                    .accessibilityIdentifier(info.failure == nil ? "start.cancel" : "start.library")
            }
            if info.canSkip { pill("Skip"''')
    replace(start, '    var canClose = false',
            '''    var canClose = false
    var installRestartDue = false
    var canRestartInstall: Bool {
        installRestartDue && step == .installing && failure == nil &&
            notes.contains { $0.id == "restart" } &&
            !notes.contains { $0.id == "attention" }
    }
    var canStopSignIn: Bool {
        step == .signingIn && canShowDesktop && failure == nil &&
            notes.contains { $0.id == "signin-slow" } &&
            !notes.contains { $0.id == "attention" || $0.id == "offline" }
    }''')
    replace(start, 'case toggleLog, showDesktop, showGame, close, skip',
            'case toggleLog, showDesktop, showGame, close, skip, stopSignIn, restartInstall')
    replace(start, '    @ObservedObject var feed: BCDStartingFeed',
            '''    @ObservedObject var feed: BCDStartingFeed
    @State private var confirmingRestart = false
    @State private var confirmingStop = false''')
    replace(start, 'Text(info.step.word)', 'Text(info.stepTitle ?? (info.canRestartInstall ? "请重开 GLaDiOS" : info.step.word))')
    replace(start, 'let any = info.canClose ||',
            'let any = info.preparationButton != nil || info.canRestartInstall || info.canClose ||')
    replace(start, '        BCDLogLines(lines: info.logLines, size: 9)',
            """        VStack(alignment: .leading, spacing: 0) {
            if info.logLines.isEmpty {
                Text(verbatim: deckText("暂无日志", "No log entries yet."))
                    .font(.footnote).foregroundStyle(DeckInk.muted)
            } else {
                BCDLogLines(lines: info.logLines, size: 9)
            }
        }""")
    # Keep the log title separate from each line and the empty state.
    replace(start, '.accessibilityLabel("Live log")',
            '''.accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: deckText("实时日志", "Live log")))''')
    replace(start, '            pill(info.logShown ? "Hide log" : "Live log", "text.alignleft", on: info.logShown) { act(.toggleLog) }',
            """            pill(info.logShown ? deckText("隐藏日志", "Hide log") : deckText("实时日志", "Live log"),
                 "text.alignleft", on: info.logShown) { act(.toggleLog) }
                .accessibilityIdentifier("start.log")""")
    replace(start, '            if info.canClose { pill("Close session"',
            '''            if info.canRestartInstall {
                pill("关闭 GLaDiOS", "power", primary: true) { confirmingRestart = true }
                    .alert("结束安装会话并关闭 GLaDiOS？", isPresented: $confirmingRestart) {
                        Button("继续等待", role: .cancel) {}
                        Button("关闭 GLaDiOS", role: .destructive) { act(.restartInstall) }
                    } message: {
                        Text("安装程序已结束。关闭后，请从主屏幕重新打开 GLaDiOS，再启动游戏。")
                    }
            }
            if info.canStopSignIn {
                pill("取消启动", "xmark.circle") { confirmingStop = true }
                    .alert("取消本次启动？", isPresented: $confirmingStop) {
                        Button("继续等待", role: .cancel) {}
                        Button("请求退出", role: .destructive) { act(.stopSignIn) }
                    } message: {
                        Text("将请求关闭这次启动。若 45 秒后仍无响应，可在游戏菜单中选择「立即结束游戏」。")
                    }
            }
            if info.canClose { pill("Close session"''')
    replace(live, '        startingGame = nil\n', '        startingGame = nil\n        dockSignInSince = nil\n')
    replace(live, '            if let note = DockInstallers.note { info.notes.append',
            '''            info.installRestartDue = DockInstallers.restartDue()
            if DockInstallers.finishedAt == nil, let note = DockInstallers.note { info.notes.append''')
    # Both library interfaces can retain a restart dialog while the installer is running.
    check_restart = '''guard DockInstallers.canCloseForRestart(drive: MadeiraDock.drive,
                running: wine_process_is_running() != 0 || wineserver_is_running() != 0) else { return }'''
    replace('BCDLiveStore', '        store.closeForRestart = {',
            '        store.closeForRestart = {\n            ' + check_restart)
    close_log = '                    LogStore.shared.log("[session-once] closed by the user for a restart")'
    replace('ContentView', close_log,
            '                    ' + check_restart.replace('\n', '\n        ') + '\n' + close_log)
    replace(live, '        case .showDesktop: dock.showDesktop(model)',
            '''        case .restartInstall:
            // A late confirmation must not terminate a new start or a game.
            guard model.current != nil, model.launching, dock.active, !dock.attention,
                  hud.starting?.info.canRestartInstall == true,
                  DockInstallers.canCloseForRestart(drive: MadeiraDock.drive, running: true),
                  startingInfo().canRestartInstall else { return }
            BCDSessionRecorder.closingOnPurpose()
            exit(0)
        case .stopSignIn:
            // Re-check after the confirmation. The client could have answered
            // while the dialog was open. Never force-end on a timer.
            guard model.current != nil, model.launching, dock.active, !dock.attention,
                  hud.starting?.info.canStopSignIn == true, startingInfo().canStopSignIn,
                  BCDDockStart.signingIn(MadeiraDock.pollReport().fields) else { return }
            dock.showDesktop(model)
            if !model.launching { model.requestQuit() }
        case .showDesktop: dock.showDesktop(model)''')
    replace(live, 'text: BCDDockStart.signInSlowText, tone: .warm',
            'text: "Steam 暂未回应，可能是连接较慢或客户端无响应。可继续等待，或取消启动后重试。", tone: .warm')
    # One guarded removal: there must not be an old tappable bar underneath.
    controls = 'BCDTouchControls'
    marker = '// MARK: - The bar over a game outside the library'
    base = read(controls)
    if base.count(marker) != 1 or not base.split(marker)[1].strip().endswith('}'):
        raise ValueError('Unexpected touch play bar')
    files[controls] = base.split(marker)[0].rstrip() + '\n'

    content = 'ContentView'
    replace(content, '''        let profile = library.steamEntry(game)
        guard profile.gameConfigText != nil''',
            '''        let profile = library.steamEntry(game)
        guard profile.steamLaunchOption != nil ||
              !profile.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
              profile.gameConfigText != nil''')
    replace(content, '    @Published var sessionPanel = false',
            '''    // The picker spans the handoff from play to the editor window.
    @Published var deckPicking = false
    var deckBarRect = CGRect.zero
    @Published var sessionPanel = false''')
    section(content, '        // Top bar: three 44pt buttons', '        guard visible, !BCDTouchFeel.controlsHidden',
            '        if topBar && deckBarRect.contains(p) { return true }\n')
    touch = 'BCDTouchLive'
    section(touch, "/// TouchControlsOverlay's top bar:", 'struct BCDTouchChromeLive:',
            '/// Desktop shortcuts plus the shared picker and editor for both session types.\n')
    replace(touch, '    @State private var picking = false\n', '')
    replace(touch, 'if model.editing && picking {', 'if model.editing && model.deckPicking {')
    replace(touch, '                    picking = false\n                    live.endPicking()',
            '                    model.deckPicking = false\n                    live.endPicking()')
    replace(touch, '                    picking = false\n                    if !openedEditor',
            '                    model.deckPicking = false\n                    if !openedEditor')
    section(touch, '                BCDTouchPlayBar(visible:', '/// The touch controls\' section of an in-game',
            '''                DeckPlayLive(viewport: geo.size, insets: BCDTouchSafeArea.insets(),
                             report: { model.deckBarRect = $0 }, menu: { model.sessionPanel = true })
                    .opacity(model.sessionPanel ? 0 : 1)
                    .allowsHitTesting(!model.sessionPanel)
                    .accessibilityHidden(model.sessionPanel)
            }
        }
        .onChange(of: model.editing) { _, editing in
            if !editing && model.deckPicking { model.deckPicking = false }
        }
    }
}

''')
    editor = 'BCDTouchEditor'
    replace(editor, '    private static let barSpace = 60.0', '    private static let barSpace = 72.0')
    section(editor, '    private var bar: some View {', '    // MARK: Layouts panel',
            '''    private var bar: some View {
        DeckEditBar(available: screen.width - insets.leading - insets.trailing,
                    hasLayouts: state.layouts.enabled, showingLayouts: layoutsOpen && state.selected == nil,
                    changed: state.changed, add: {
            layoutsOpen = false
            actions.add()
        }, layouts: {
            actions.select(nil)
            layoutsOpen.toggle()
        }, revert: actions.revert, done: actions.done)
    }

''')

    # Keep the layout list's unsaved-edit and read-only guards. Default to
    # cancel for replacement, just as for deletion and the session quit sheet.
    layouts = 'BCDTouchLayouts'
    replace(layouts, 'focusPrefix + (layouts.readOnly ? ".confirm.replace" : ".confirm.keep")',
            'focusPrefix + ".confirm.cancel"')
    replace(layouts, '@MainActor protocol BCDTouchMenuActions: BCDTouchLayoutActions {',
            '''@MainActor protocol BCDTouchMenuActions: BCDTouchLayoutActions {
    var menuState: BCDTouchMenuState { get }''')
    section(layouts, '            Toggle(isOn: Binding(get: { state.visible }', '            if state.visible {',
            '''            DeckPadToggle(visible: state.visible, prefix: focusPrefix) { actions.setVisible(!actions.menuState.visible) }
''')
    replace(layouts, 'private struct BCDTouchStepperModifier: ViewModifier {',
            '''private struct BCDTouchStepperModifier: ViewModifier {
    @EnvironmentObject private var focus: BCDFocus''')
    replace(layouts, '            .bcdFocusable(id, cornerRadius: 14) {}',
            '''            .bcdFocusable(id, cornerRadius: 12) {
                focus.deckAdjusting = focus.deckAdjusting == id ? nil : id
            }''')
    replace(layouts, '                .tint(BCDStyle.fuchsia)', '                .tint(DeckInk.active)')
    replace(layouts, '                .frame(minHeight: 40)', '                .frame(minHeight: 44)')
    replace(layouts, '                BCDTouchPanelButton(title: "Edit controls", symbol: "slider.horizontal.3", prominent: true) { edit() }\n                    .bcdTouchFocus(focusPrefix, "edit", radius: 21) { edit() }',
            '''                Button(action: edit) {
                    Label("编辑虚拟手柄", systemImage: "slider.horizontal.3").font(.headline)
                        .foregroundStyle(DeckInk.onAccent).frame(maxWidth: .infinity, minHeight: 46)
                        .background(DeckInk.active, in: RoundedRectangle(cornerRadius: 11))
                }
                .buttonStyle(DeckPress())
                .bcdTouchFocus(focusPrefix, "edit", radius: 11, action: edit)''')

    # Toolbar width changes in place as touch controls are shown/hidden.
    # An explicit HUD position is still the player's choice.
    replace('BCDHUDLive', 'Int(model.menuButtonRect.minX), Int(model.menuButtonRect.minY)]',
            'Int(model.menuButtonRect.minX), Int(model.menuButtonRect.minY), Int(model.menuButtonRect.width)]')

    # Keep explicit and dragged positions unchanged. The slot chooser can
    # return the least obstructed slot even when it covers the menu button.
    replace('BCDHUDView', """            case .at(let point): origin = point
            }
            return CGPoint(x: origin.x + box.width / 2, y: origin.y + box.height / 2)""",
            """            case .at(let point): origin = point
            }
            let area = CGRect(x: insets.leading + 2, y: insets.top + 2,
                              width: max(0, viewport.width - insets.leading - insets.trailing - 4),
                              height: max(0, viewport.height - insets.top - insets.bottom - 4))
            let frame = CGRect(origin: origin, size: box)
            let adjusted = DeckPlayLayout.freeHUDOrigin(frame, in: area,
                bars: BCDHUDPlacement.bars(picture: feed.picture(), viewport: viewport), avoiding: feed.avoid(viewport))
            return CGPoint(x: adjusted.x + box.width / 2, y: adjusted.y + box.height / 2)""")

    # Pulse sends a complete String to accessibilityLabel, outside the
    # translated view constructors. Keep the spoken count in sync with %.0f.
    replace('BCDHUDCore', '''        guard d.fps > 0 else { return "No frames yet" }
        let made = d.madeFps.rounded()
        return made >= 1 ? String(format: "%.0f frames a second, and %.0f more made by frame generation", d.fps, made)
            : String(format: "%.0f frames a second", d.fps)''',
            '''        guard d.fps > 0 else { return deckText("还没有画面", "No frames yet") }
        let made = d.madeFps.rounded()
        let one = d.fps.rounded(.toNearestOrEven) == 1
        if made >= 1 {
            let format = deckText("游戏每秒渲染 %.0f 帧，另外生成 %.0f 帧",
                                  one ? "%.0f frame a second, and %.0f more made by frame generation"
                                      : "%.0f frames a second, and %.0f more made by frame generation")
            return String(format: format, d.fps, made)
        }
        return String(format: deckText("每秒 %.0f 帧", one ? "%.0f frame a second" : "%.0f frames a second"), d.fps)''')

    # Sample the mixer's last completed pass at the report HUD's existing cadence.
    replace('BCDHUDCore', '    var playSeconds = 0',
            '    var deckAudio: String?\n    var playSeconds = 0')
    replace('BCDHUDCore', '        rows.append(.line(tail))',
            '''        if let audio = d.deckAudio { tail.append(BCDHUDSegment(text: audio)) }
        rows.append(.line(tail))''')
    replace('BCDHUDLive', '        d.playSeconds = max(0, Int(Date().timeIntervalSince(model.launchStartedAt)))',
            '''        if setup.layout == .report { d.deckAudio = DeckMediaLive.audio }
        d.playSeconds = max(0, Int(Date().timeIntervalSince(model.launchStartedAt)))''')

    # The controls live in a second UIWindow. After Wine exits the original
    # non-library branch otherwise places a live toolbar over the library.
    replace('Library', '        current = nil; activeEntry = nil; menu = false; sessionMessage = ""',
            '''        current = nil; activeEntry = nil; menu = false; sessionMessage = ""
        pendingMenuFPS = nil
        controls.deckBarRect = .zero
        controls.deckPicking = false
        controls.sessionPanel = false
        TouchControlsHost.finishSession()''')
    # A forced interface rotation need not produce a device orientation
    # notification. Follow the app's game window after either layout pass.
    replace(content, 'final class ControlsWindow: UIWindow {',
            '''final class ControlsWindow: UIWindow {
    let deckViewport = DeckControlViewport()

    override func layoutSubviews() {
        super.layoutSubviews()
        deckViewport.check(self)
    }
''')
    replace(content, '            applyDisplayMode(reason: "layout")',
            '''            TouchControlsHost.follow(w)
            applyDisplayMode(reason: "layout")''')
    replace(content, '        window?.frame = scene.coordinateSpace.bounds',
            '''        if let game = MetalBackedView.keyboardTarget?.window, game.windowScene === scene {
            follow(game)
        } else {
            window?.frame = scene.coordinateSpace.bounds
        }''')
    replace(content, '    private static var window: ControlsWindow?\n\n    static func attach() {',
            '''    private static var window: ControlsWindow?

    @MainActor static func follow(_ game: UIWindow) {
        guard let window else { return }
        window.deckViewport.follow(game, overlay: window)
    }

    static func finishSession() {
        guard let old = window else { return }
        old.isHidden = true
        old.rootViewController = nil
        window = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    @MainActor static func attach() {
        // A delayed rotation notification may arrive after the game ended.
        guard LibraryModel.shared.current != nil else { return }''')
    replace(content, '        if sessionModel.desktopHome || (BCDDuoFeatures.active && sessionModel.current == nil) { return nil }',
            '        if sessionModel.desktopHome || sessionModel.current == nil { return nil }')
    replace(content, '                if landscape && !library.desktopHome && (!BCDDuoFeatures.active || session) {',
            '''                // The Settings editor is hosted without a running game.
                if landscape && !library.desktopHome && (session || m.editing) {''')
    # A read failure is not an empty set of profiles. Retry it before saving,
    # and publish a change only after the complete file has been committed.
    feel = 'BCDSessionFeelLive'
    replace(feel, '    private var all: [String: BCDSessionFeel] = [:]',
            '''    private var all: [String: BCDSessionFeel]?
    private var loadedData: Data?
    private(set) var saveError: String?''')
    replace(feel, '        saved = all[BCDSessionFeelFile.key(', '        saved = all?[BCDSessionFeelFile.key(')
    replace(feel, '''        all[BCDSessionFeelFile.key(forWindowsPath: entry.windowsPath)] = next.isEmpty ? nil : next
        persist()''', '        guard persist(next.isEmpty ? nil : next, for: entry) else { return [] }')
    replace(feel, '''        all[BCDSessionFeelFile.key(forWindowsPath: entry.windowsPath)] = nil
        persist()''', '        guard persist(nil, for: entry) else { return }')
    replace(feel, '            pointerBefore = nil\n        }',
            '''            pointerBefore = nil
            let input = InputSettings.shared
            pointerAtStart = (input.mode, input.relative ? input.sensRel : input.sensAbs)
        }''')
    section(feel, '    private func loadAll() {', '\n}', '''    private func loadAll() {
        saveError = nil
        readProfiles()
    }

    private func profileData(at url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func readProfiles() {
        do {
            guard let url = Self.fileURL else { throw CocoaError(.fileReadUnknown) }
            loadedData = try profileData(at: url)
            guard let data = loadedData else { all = [:]; return }
            let decoded = try JSONDecoder().decode([String: BCDSessionFeel].self, from: data)
            all = decoded.mapValues { $0.sanitized() }.filter { !$0.value.isEmpty }
        } catch {
            loadedData = nil
            all = nil
            if saveError == nil { saveError = error.localizedDescription }
        }
    }

    private func persist(_ value: BCDSessionFeel?, for entry: LibraryEntry) -> Bool {
        let retrying = all == nil
        if retrying { readProfiles() }
        guard var next = all else { return false }
        let key = BCDSessionFeelFile.key(forWindowsPath: entry.windowsPath)
        // A profile recovered on retry did not seed this session. Keep its
        // original read error until the game is reopened with that profile.
        guard (next[key] ?? BCDSessionFeel()) == saved else { return false }
        do {
            guard let url = Self.fileURL else { throw CocoaError(.fileWriteUnknown) }
            // Even an unchanged save needs the file we loaded. A retry just read it above.
            if !retrying {
                let disk = try profileData(at: url)
                guard disk == loadedData else {
                    throw CocoaError(disk == nil ? .fileReadNoSuchFile : .fileWriteFileExists)
                }
            }
            saveError = nil
            guard next[key] != value else { return true }
            next[key] = value
            if next.isEmpty {
                try FileManager.default.removeItem(at: url)
                loadedData = nil
            } else {
                guard let data = BCDSessionFeelFile.encode(next) else { throw CocoaError(.fileWriteUnknown) }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                loadedData = data
            }
            all = next
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }''')
    replace('BCDMenuMore', '        if let note = saveNote {',
            '''        if let error = feel.saveError {
            rows.append(BCDMenuRow(id: "mm.save.error", title: error, symbol: "exclamationmark.triangle", kind: .note(.normal)))
        } else if let note = saveNote {''')
    replace('BCDMenuMore', '            let words = feel.saveForGame()',
            '''            let words = feel.saveForGame()
            if feel.saveError != nil { saveNote = nil; break }''')
    replace('BCDMenuMore', 'if row == "mm.forget", answer == "forget" { feel.forgetForGame() }',
            '''if row == "mm.forget", answer == "forget" {
            feel.forgetForGame()
            saveNote = nil
        }''')
    replace('BCDMenuMore', '''"What Windows has open: bring one to the front" + (BCDWindowsLive.shared.desktopSession ? "，也可以显示桌面。" : ".")''',
            '''"查看已打开的窗口并切换到前台" + (BCDWindowsLive.shared.desktopSession ? "，也可以显示桌面。" : "。")''')
    # Main-pool usage is not FEX capacity. Publish the low-region size once
    # at the existing handoff without reading logs or sampling VM during play.
    replace('BCDHUDCore', '    var jitTotalMB: Int?',
            '    var jitTotalMB: Int?\n    var jitCodeMiB: Int?')
    replace('BCDHUDCore', r'''        if let used = d.jitUsedMB, let total = d.jitTotalMB, total > 0 { system.append(BCDHUDSegment(text: "JIT \(used)/\(total)")) }''',
            r'''        if let used = d.jitUsedMB, let total = d.jitTotalMB, total > 0 {
            if let code = d.jitCodeMiB, code > 0 {
                rows.append(.line([BCDHUDSegment(text: "JIT 主池 \(used)/\(total)"),
                                   BCDHUDSegment(text: "FEX 代码区 \(code) MiB")]))
            } else { system.append(BCDHUDSegment(text: "JIT \(used)/\(total)")) }
        }''')
    replace('BCDHUDCore', r'''            return BCDHUDSegment(text: "JIT \(used)/\(total) MB")''',
            r'''            if let code = d.jitCodeMiB, code > 0 {
                return BCDHUDSegment(text: "JIT 主池 \(used)/\(total) · FEX \(code) MiB")
            }
            return BCDHUDSegment(text: "JIT \(used)/\(total) MB")''')
    replace('BCDHUDLive', '@MainActor final class BCDHUDLive {',
            '@MainActor final class BCDHUDLive {\n    static var deckCodeMiB: Int?')
    replace('BCDHUDLive', '            madeira_hud_jit_pool(&used, &total)',
            '            madeira_hud_jit_pool(&used, &total)\n            d.jitCodeMiB = Self.deckCodeMiB')
    replace(content, '                if let low = StikJITHelper.poolLow {',
            '''                let codeCapacity = StikJITHelper.poolLow.map { $0.size >> 20 }
                DispatchQueue.main.async { BCDHUDLive.deckCodeMiB = codeCapacity }
                if let low = StikJITHelper.poolLow {''')

    # Only display copy. The state machine compares the English outcome IDs.
    replace('BCDGamePageLive', 'words.append(kept ? "kept" : "taken back")',
            'words.append(kept ? "已保留" : "已撤销")')
    for code, old, translated in (
        ('crashed', 'crashed', '发生崩溃'), ('killed','was closed by iOS (memory)','因内存不足被系统关闭'),
        ('hung', 'froze', '失去响应'), ('exited-early', 'closed before it got going', '启动后提前退出'),
    ):
        replace('AutoTune', f'case "{code}": return "{old}"', f'case "{code}": return "{translated}"')
    replace('AutoTune', 'default: return "ended"', 'default: return "已结束"')
    replace(editor, '''                .frame(width: 36, height: 36)
                .background(Circle().fill(BCDStyle.ground.opacity(0.6)))''',
            '''                .frame(width: 44, height: 44)
                .background(Circle().fill(DeckInk.inset))''')
    replace(layouts, '.frame(maxWidth: .infinity, minHeight: 42)', '.frame(maxWidth: .infinity, minHeight: 44)')
    # One setting for library games, an optional override on each saved entry,
    # and the same value in the live menu. A legacy entry follows Settings.
    replace('BCDSettingsSections', '    @ObservedObject var backend: Backend\n    @EnvironmentObject private var model: BCDSettingsModel\n    @State private var editing = false',
            '''    @ObservedObject var backend: Backend
    @EnvironmentObject private var model: BCDSettingsModel
    @AppStorage(DeckPlayVisibility.key) private var deckPlayBar = true
    @State private var editing = false''')
    replace('BCDSettingsSections', '                BCDSettingsToggleRow(id: id("touch"), title: "Touch controls"',
            '''                BCDSettingsToggleRow(id: id("deckBar"), title: "显示游戏悬浮栏",
                                     note: DeckPlayVisibility.hint, isOn: deckPlayBar) { deckPlayBar = $0 }
                BCDSettingsToggleRow(id: id("touch"), title: "Touch controls"''')
    replace('Library', '    var controllerMode: String?\n',
            '    var controllerMode: String?\n    var deckPlayBar: Bool?\n')
    replace('Library', '    @Published var current: UUID?\n',
            '    @Published var current: UUID?\n    @Published var deckBar = DeckPlayVisibility()\n')
    replace('Library', '        activeEntry = entry; current = entry.id;',
            '''        menuButtonRect = .zero
        pendingMenuFPS = nil
        deckBar = DeckPlayVisibility(fallback: entry.desktop == true || DeckPlayVisibility.global,
                                     override: entry.deckPlayBar)
        activeEntry = entry; current = entry.id;''')
    # Session saves always start from the current row, including its latest metadata.
    # Keep explicit saves byte-preserving, even for canonically equivalent renames.
    model = 'final class LibraryModel: ObservableObject {'
    replace('Library', model, 'extension LibraryEntry: Equatable {}\n\n' + model)
    # A failed save can leave the session at 40 and its library entry at 60.
    # Remember only a change made by this menu in this session, never a native pacing override.
    anchor = '    func setFPS(_ mode: Int) {'
    replace('Library', anchor, anchor + '''
        if mode != fpsMode {
            let prior = pendingMenuFPS
            pendingMenuFPS = nil
            if deckTool == nil, let current, let row = entries.first(where: { $0.id == current }),
               row.desktop != true, row.fpsMode == 1,
               fpsMode == 1 || (prior?.id == current && prior?.path == row.relativePath && prior?.mode == fpsMode) {
                pendingMenuFPS = (current, row.relativePath, mode)
            }
        }''')
    replace('Library', '            entry.fpsMode = fpsMode; entry.performance = performance',
            '''            entry.selectFPS(fpsMode)
            if let choice = pendingMenuFPS, choice.id == id, choice.path == entry.relativePath,
               choice.mode == 1, fpsMode == 1 {
                var edits = entry.iDeckStandardEdits ?? .init()
                edits.fps = true
                entry.iDeckStandardEdits = edits
            }
            // Keep the pending choice for another save only when the row has not caught up.
            defer {
                if pendingMenuFPS != nil, entries.indices.contains(i),
                   entries[i].fpsMode != 1 || entries[i].iDeckStandardEdits?.fps == true {
                    pendingMenuFPS = nil
                }
            }
            entry.performance = performance''')
    replace('Library', '        if let id = current, var entry = entries.first(where: { $0.id == id }) {',
            '''        var next = entries
        if let id = current, let i = next.firstIndex(where: { $0.id == id }) {
            var entry = next[i]''')
    replace('Library', '\n            save(entry)\n        }\n    }', '''
            guard !readOnly else { save(entry); return }
            entry.trackStandardEdits(from: next[i])
            GameRecommendations.prepare(&entry, new: false)
            // A tap can keep the value already on disk. Honour it for this save
            // without marking a default as edited for a future recommendation.
            if savedMenuFPS == nil { entry.fpsMode = fpsMode }
            if savedMenuScale == nil && sessionTools { entry.display = displayMode.rawValue }
            // Duo Home also uses entries notifications to refresh Auto-tune badges.
            // A player can clear and re-enter a custom label using a different Unicode spelling.
            if BCDDuoFeatures.active || entry != next[i] || !zip(entry.controls ?? [], next[i].controls ?? []).allSatisfy({
                ($0.face?.text ?? "").utf8.elementsEqual(($1.face?.text ?? "").utf8)
            }) {
                next[i] = entry
                guard persist(next) else { return }
            }
            savedMenuFPS = fpsMode
            savedMenuScale = displayMode
        }
    }''')
    replace('Library', '            entry.touchControls = controls.visible\n',
            '            entry.touchControls = controls.visible\n            entry.deckPlayBar = deckBar.override\n')
    # A local recommendation can become applicable after launch. An unrelated menu
    # save must not copy this session's old cap or scaling back over the current row.
    anchor = '    private var savedControls: [TouchControl] = []'
    replace('Library', anchor, '''    // nil means the player explicitly chose the setting since the last save.
    private var savedMenuFPS: Int? = 1
    private var savedMenuScale: DisplayMode? = .fit
    func menuPickedFPS() { savedMenuFPS = nil }
    func menuPickedScale() { savedMenuScale = nil }
''' + anchor)
    anchor = '        opacity = min(max(entry.controlOpacity ?? 0.7, 0.15), 1)'
    replace('Library', anchor, '''        // Play may already have prepared new fields but failed to write the library.
        let stored = entries.first { $0.id == entry.id } ?? entry
        savedMenuFPS = stored.fpsMode
        savedMenuScale = stored.displayMode
''' + anchor)
    replace(live, 'model.setFPS(mode)', 'model.menuPickedFPS(); model.setFPS(mode)')
    replace(live, 'model.displayMode = mode', 'model.menuPickedScale(); model.displayMode = mode')
    replace('Library', 'entry.selectFPS(fpsMode)', 'if savedMenuFPS != fpsMode { entry.selectFPS(fpsMode) }')
    replace('Library', 'if MadeiraConfig.flag("MADEIRA_SESSION_TOOLS") { entry.display = displayMode.rawValue }',
            '''let sessionTools = MadeiraConfig.flag("MADEIRA_SESSION_TOOLS")
            if sessionTools, savedMenuScale != displayMode || (entry.display == nil && displayMode == .fit) {
                entry.display = displayMode.rawValue
            }''')
    replace('Library', '        controls.deckBarRect = .zero',
            '        menuButtonRect = .zero\n        controls.deckBarRect = .zero')
    page = 'BCDGamePageLive'
    # Do not prefix an already localized "跟随默认" with a second "默认 · ".
    replace('BCDGamePage', 'if isDefault && !label.localizedCaseInsensitiveContains("default")',
            'if isDefault && !label.contains("默认") && !label.localizedCaseInsensitiveContains("default")')
    replace(page, '            Self.toggle("touch", "Touch controls", entry.touchControls,',
            '''            BCDGameSetting(id: "deckBar", title: "游戏悬浮栏", kind: .choice([
                BCDGameChoice(value: "", label: entry.desktop == true || DeckPlayVisibility.global ? "跟随默认（显示）" : "跟随默认（隐藏）"),
                BCDGameChoice(value: "1", label: "显示"),
                BCDGameChoice(value: "0", label: "隐藏")
            ]), value: entry.deckPlayBar.map { $0 ? "1" : "0" } ?? "", note: DeckPlayVisibility.hint),
            Self.toggle("touch", "Touch controls", entry.touchControls,''')
    replace(page, '        case "touch": change(game) { $0.touchControls = on }',
            '''        case "deckBar": change(game) { $0.deckPlayBar = value.isEmpty ? nil : on }
        case "touch": change(game) { $0.touchControls = on }''')
    replace(live, '            model.$desktopHome.map { _ in () }.eraseToAnyPublisher(),',
            '''            model.$deckBar.map { _ in () }.eraseToAnyPublisher(),
            model.$desktopHome.map { _ in () }.eraseToAnyPublisher(),''')
    replace(live, '        hud.showsMenuButton = running && !model.launching',
            '''        hud.showsMenuButton = running && !model.launching && model.deckBar.visible
        if !hud.showsMenuButton { model.menuButtonRect = .zero }''')
    replace(live, '        model.menuButtonRect = frame',
            '        model.menuButtonRect = hud.showsMenuButton ? frame : .zero')
    replace(live, '        var controller: [BCDMenuRow] = []',
            '''        out.append(BCDMenuSection(id: "deckBar", rows: [
            BCDMenuRow(id: "deckBar", title: "显示游戏悬浮栏", detail: DeckPlayVisibility.hint,
                       kind: .toggle(model.deckBar.visible))
        ]))
        var controller: [BCDMenuRow] = []''')
    replace(live, '        case "shot.photos": BCDScreenshotLive.toPhotos = on',
            '''        case "deckBar":
            model.deckBar.setVisible(on)
            if !on { model.menuButtonRect = .zero }
        case "shot.photos": BCDScreenshotLive.toPhotos = on''')
    replace(content, 'library.launching || library.menuButtonRect.contains(point)',
            'library.launching || (library.deckBar.visible && library.menuButtonRect.contains(point))')
    replace(content, '        FoldTabletop.shared.attach(to: self)',
            '        DeckMenuHold.install(on: self)\n        FoldTabletop.shared.attach(to: self)')


def cloud_launch(replace, section):
    # Reserve the retry before scheduling settleCloud. cloudWaitingFor is
    # published inside that task, too late to stop two Plays in the same turn.
    replace('ContentView', '        guard let hold = SteamOwnedLibrary.shared.cloudHold(appID) else { return true }\n'
                           '        library.cloudRetry = retry',
            '''        guard library.cloudRetry == nil, SteamOwnedLibrary.shared.cloudWaitingFor == nil else { return false }
        guard let hold = SteamOwnedLibrary.shared.cloudHold(appID) else { return true }
        library.cloudRetry = (appID, name, retry)''')
    section('ContentView', '        guard SteamOwnedLibrary.shared.cloudWaitingFor == nil', '\n    }',
            '''        guard let request = library.cloudRetry, request.appID == appID else { return }
        Task { @MainActor in
            if let hold = await SteamOwnedLibrary.shared.settleCloud(appID) {
                library.cloudNotice = cloudNotice(appID, name: request.name, hold: hold)
            } else {
                library.cloudRetry = nil
                request.play()
            }
        }''')

    # A retry can produce the very same message. Late actions and dismissal
    # from the previous presentation must not answer the new question.
    replace('Library', '    struct CloudNotice: Equatable {',
            '''    struct CloudNotice: Equatable {
        let id = UUID()''')
    replace('Library', '    var cloudRetry: (() -> Void)?',
            r'''    var cloudRetry: (appID: Int, name: String, play: () -> Void)?
    enum CloudAction { case cancel, choose, play, sync((Int) -> Void) }

    @MainActor func answerCloud(_ notice: CloudNotice, _ action: CloudAction) {
        guard cloudNotice?.id == notice.id, let request = cloudRetry, request.appID == notice.appID else { return }
        cloudNotice = nil
        switch action {
        case .sync(let wait):
            wait(notice.appID)
        case .cancel:
            cloudRetry = nil
        case .choose:
            cloudRetry = nil
            showDetail = entries.first { $0.steamAppID == notice.appID }?.id
        case .play:
            cloudRetry = nil
            LogStore.shared.log("[steam-cloud] app=\(notice.appID) before-play: launched anyway")
            cloudBypass = notice.appID
            defer { cloudBypass = nil }  // Play can return before reaching cloudClear.
            request.play()
        }
    }''')
    # SwiftUI can coalesce nil and an immediate retry into one update.
    # Change only the alert presenter's identity, never the game library's.
    section('ContentView', '            .alert(library.cloudNotice?.title',
            '            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)',
            '''            .background {
                if !BCDDuoFeatures.active, let notice = library.cloudNotice {
                    Color.clear
                        .allowsHitTesting(false)
                        .alert(notice.title, isPresented: Binding(
                            get: { library.cloudNotice?.id == notice.id },
                            set: { shown in
                                // Let the selected button consume its notice first.
                                if !shown { Task { @MainActor in library.answerCloud(notice, .cancel) } }
                            })) {
                            switch notice.kind {
                            case .syncing: Button("Sync first") { library.answerCloud(notice, .sync(cloudWait)) }
                            case .unchecked: Button("Try again") { library.answerCloud(notice, .sync(cloudWait)) }
                            case .conflict: Button("Choose saves") { library.answerCloud(notice, .choose) }
                            }
                            Button("Play anyway") { library.answerCloud(notice, .play) }
                            Button("Cancel", role: .cancel) { library.answerCloud(notice, .cancel) }
                        } message: { Text(notice.message) }
                        .id(notice.id)
                }
            }
''')
    # Duo focus registers row actions on appearance. Reusing a card during
    # dismissal can leave every row pointing to the previous cloud notice.
    replace('BCDMenu', '    var cancel: (() -> Void)? = nil',
            '    var cancel: (() -> Void)? = nil\n    var cardID: UUID? = nil')
    # A cloud choice is still reversible until the host takes closed().
    # Keep the matching cancel callback even after pick has removed content.
    replace('BCDMenu', '    private var afterClose: (() -> Void)?',
            '''    private var afterClose: (() -> Void)?
    private var cancelCloud: (() -> Void)?
    var closingCloud: Bool { !isOpen && cancelCloud != nil }''')
    replace('BCDMenu', '        self.content = content',
            '''        guard !closingCloud else { return }
        cancelCloud = content.cardID == nil ? nil : content.cancel
        self.content = content''')
    replace('BCDMenu', '        afterClose = content?.cancel',
            '''        if closingCloud { afterClose = cancelCloud; return }
        afterClose = content?.cancel''')
    replace('BCDMenu', '        defer { afterClose = nil }',
            '        defer { afterClose = nil; cancelCloud = nil }')
    # A page change can detach the host before its onChange. Cancel a
    # closing choice, but leave an unanswered notice for the next appearance.
    replace('BCDMenu', '''                guard model.isOpen else { return }
                model.dismiss()
                focus.closeLayer(prefix)''',
            '''                let closing = model.closingCloud
                guard model.isOpen || closing else { return }
                model.dismiss()
                focus.closeLayer(prefix)
                if model.closingCloud {
                    let cancel = model.closed()
                    if closing { cancel?() }
                }''')
    # Check before page and prompt routing. Back must not reopen the notice.
    replace('BCDLiveFrontEnd', '    private func command(_ name: String) {',
            '''    private func command(_ name: String) {
        if systemMenu.closingCloud {
            if name == "back" { systemMenu.dismiss() }
            return
        }''')
    card = 'BCDMenuCard(content: content, prefix: prefix) { model.pick($0) }'
    replace('BCDMenu', card, card + '.id(content.cardID)')
    section('BCDLiveFrontEnd', '            let matches = { library.cloudNotice.map', '        } else if let entry = live.graphicsTip',
            '''            let cancel = { library.answerCloud(notice, .cancel) }
            let first: BCDMenuItem
            switch notice.kind {
            case .syncing: first = item("sync", "Sync first") { library.answerCloud(notice, .sync(waitForCloud)) }
            case .unchecked: first = item("retry", "Try again") { library.answerCloud(notice, .sync(waitForCloud)) }
            case .conflict: first = item("choose", "Choose saves") { library.answerCloud(notice, .choose) }
            }
            let items = [first, item("anyway", "Play anyway") {
                library.answerCloud(notice, .play)
            }, item("cancel", "Cancel", checked: true, run: cancel)]
            systemMenu.show(BCDMenuContent(title: notice.title, items: items, message: notice.message,
                                           cancel: cancel, cardID: notice.id))
''')
