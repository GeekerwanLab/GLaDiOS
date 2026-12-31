"""Adapt the engine's presentation models without changing game actions or storage."""


def settings_details(read, replace):
    """Preserve the engine's controls, footers and availability checks."""
    unit = "BCDSettingsSections"
    # The native split view already pins the section title. Keep the
    # description and any nested sign-in heading, including its Back button.
    replace("BCDSettings", ".navigationTitle(model.selected.title)",
            ".environment(\\.deckSettingsHasNavigationTitle, true)\n            .navigationTitle(model.selected.deckLabel.0)")
    for name, declaration in (("BCDSettings", "struct BCDSettingsDetail: View {"),
                              ("BCDSectionKit", "    struct Page<Content: View>: View {")):
        indent = "        " if name == "BCDSectionKit" else "    "
        replace(name, declaration, declaration + "\n" + indent +
                r"@Environment(\.deckSettingsHasNavigationTitle) private var hasNavigationTitle")
    title = "Text(verbatim:section.deckLabel.0).font(.system(size:layout == .pad ? 28 : 23,weight:.bold))"
    replace("BCDSettings", title, "if !hasNavigationTitle { " + title + " }")
    replace("BCDSettings", ".accessibilityAddTraits(.isHeader)\n                    content",
            ".accessibilityAddTraits(hasNavigationTitle ? [] : .isHeader)\n                    content")
    title = "                    Text(title).bcdFont(.title, 28).accessibilityAddTraits(.isHeader)"
    replace("BCDSectionKit", title, "                    if !hasNavigationTitle || back != nil {\n    " +
            title + "\n                    }")
    replace("BCDSettings", ".bcdFocusable(BCDSettingsID.back, cornerRadius: 18)",
            ".accessibilityIdentifier(BCDSettingsID.back)\n        .bcdFocusable(BCDSettingsID.back, cornerRadius: 18)")
    replace("BCDSettings", '.accessibilityLabel("Back to Settings")',
            '.accessibilityIdentifier(BCDSettingsID.back)\n            .accessibilityLabel(deckText("返回设置", "Back to Settings"))')
    replace("BCDSettingsAll", "                .focused($typing, equals: .search)",
            '                .accessibilityIdentifier("settings.all.search")\n                .focused($typing, equals: .search)')
    replace(unit, '"Direct3D, DXMT and MetalFX in All settings."',
            'deckText("在「高级设置」中调整 Direct3D、DXMT 和 MetalFX。", "Adjust Direct3D, DXMT and MetalFX in Advanced Settings.")')
    replace(unit, 'title: "MetalFX upscaling",',
            'title: deckText("MetalFX 纯空域超分", "MetalFX Spatial Upscaling"),')
    replace(unit, 'BCDSettingsChoice(value: BCDUpscale.fit, label: "To the screen")',
            'BCDSettingsChoice(value: BCDUpscale.fit, label: DeckUpscaling.fit)')
    replace(unit, '''"Apple's MetalFX draws each frame smaller and scales it up: faster, a little softer."''',
            '''deckText("这是 Windows 游戏的默认空域倍率。单款游戏可在「游戏选项 › 推荐 › 超分」中单独设置。开启分级超分后不会再叠加此倍率。",
                                                "Default spatial scale for Windows games. To change it for one game, open Upscaling on the first tab of Game Options. Two-stage upscaling uses its own scale.")''')
    replace(unit, '"Every logging switch in All settings."',
            'deckText("在「高级设置」中查看全部日志开关。", "See all logging switches in Advanced Settings.")')
    replace("BCDGamePageLive",
            '"Starts through BCD Dock request 512 MB for every Steam game until BCD closes. An explicit JIT pool size in All Settings takes priority."',
            'deckText("在关闭 GLaDiOS 前，通过 Steam 客户端启动的所有游戏都会申请 512 MB 的 JIT 内存池。「设置 › 更多 › 高级设置」中指定的大小优先。", '
            '"Games launched through the Steam client request a 512 MB JIT pool until GLaDiOS closes. A size specified in Settings › More › Advanced Settings takes priority.")')

    # Location may be a direct row or a child of Saves & Files. Search
    # takes the player to the same place in either layout.
    storage = read(unit)
    start = storage.index('footer: "Choose a folder on a USB-C SSD or drive in Files,')
    end = storage.index('") {', start) + 1
    replace(unit, storage[start:end],
            r'''footer: deckText("在“文件”中选择 USB-C 移动硬盘或文件夹。Windows 会为其分配盘符，也可通过 C:\\External\\<名称> 访问。Steam 库会自动出现在游戏库中。其他游戏请点“查找游戏”。\n\n在游戏详情页可将 Steam 游戏安装到硬盘上的 <名称>\\SteamLibrary。要在设备和硬盘之间移动游戏，请在「游戏选项」中搜索「位置」。\n\n建议使用 exFAT 或 APFS。iPhone 和 iPad 只能读取 NTFS。游戏时保持硬盘连接。重新插入后若未自动打开，请点按硬盘并选择“重新连接”。",
                                                 "Select a USB-C drive or a folder in Files. Windows assigns it a drive letter and exposes it as C:\\External\\<name>. Steam libraries appear automatically. Use Find Games to add other games.\n\nInstall Steam games to <name>\\SteamLibrary from the game page. To move games between this device and the drive, search Game Options for Location.\n\nUse exFAT or APFS. NTFS is read-only on iPhone and iPad. Keep the drive connected while playing. If it doesn’t open automatically after reconnecting, tap the drive and choose Reconnect.")''')
    replace("BCDGamePageLive", '''"BCD Dock needs Valve's client components first: download them in Settings › BCD Dock."''',
            '''deckText("请先在「设置 › 更多 › Steam 客户端」下载 Valve 客户端组件。",
                                            "Download Valve’s client components in Settings › More › Steam Client first.")''')
    replace("MadeiraDock",
            '''"This build of the Steam client isn't one BCD Dock supports. Dock works only with client builds it has checked; the client's fingerprint and the check that failed are in the log. Open Settings > BCD Dock and choose Replace client components, then try again."''',
            '''deckText("此 Steam 客户端版本未通过校验。日志中记录了客户端指纹和失败的检查项。请前往「设置 › 更多 › Steam 客户端」选择「替换客户端组件」，然后重试。",
                                    "This Steam client build failed verification. The log contains its fingerprint and the failed check. In Settings › More › Steam Client, choose Replace Client Components, then try again.")''')

    def move(start, end, before):
        source = read(unit)
        i = source.index(start)
        block = source[i:source.index(end, i + len(start))]
        replace(unit, block, "")
        replace(unit, before, block + before)

    # Put orientation next to the frame cap. The 32-bit driver belongs with
    # compatibility options, not between two frequently changed settings.
    orientation = '                BCDSettingsValueRow(id: BCDSettingsID.control(.graphics, "orientation")'
    move('                BCDSettingsValueRow(id: BCDSettingsID.control(.graphics, "d3d9")',
         orientation, '                BCDSettingsToggleRow(id: BCDSettingsID.control(.graphics, "present-fx")')
    move(orientation, '            }\n            BCDSettingsGroup(title: "Performance HUD"',
         '                BCDSettingsValueRow(id: BCDSettingsID.control(.graphics, "metalfx")')
    # The controller test and global gamepad switch stay in the main list.
    first_advanced = '                BCDSettingsValueRow(id: id("controller-api"),'
    replace(unit, first_advanced, '''            }
            DeckSettingsDisclosure(topic: .controller) {
''' + first_advanced)
    move('            BCDSettingsGroup(title: "Controllers")',
         '            DeckSettingsDisclosure(topic: .controller)',
         '            BCDSettingsGroup(title: "Pointer",')
    move('                speedRow("mouse-speed",',
         '            }\n            BCDSettingsGroup(title: "Mouse",',
         '                if backend.mouseNeedsAssistiveTouch {')
    move('                BCDSettingsGroup(title: "Memory for games")',
         '                BCDSettingsGroup(title: "Speed and power")',
         '                if backend.restartNeeded { BCDSettingsNotice(text: bcdSettingsRestartNote) }\n            }\n            BCDSettingsGroup(title: "In the background"')
    # Leave the active layout and editor in reach. Preserve all of the
    # backend's capability checks inside the management section.
    source = read(unit)
    start = source.index('                    if backend.canSaveLayouts {', source.index('struct BCDControlsSettings<'))
    layout = source[start:source.index('                }\n                BCDSettingsActionRow(id: id("edit")', start)]
    replace(unit, layout, "")
    advanced = '            DeckSettingsDisclosure(topic: .pointer,'
    layout_group = '''            if backend.layoutsShown, backend.canSaveLayouts {
                DeckSettingsDisclosure(topic: .layouts) {
''' + layout + '''                }
            }
'''
    # Saves must not move below an arbitrarily long list of games. Keep
    # the importer and the share sheet attached to their original group.
    move('            BCDSettingsGroup(title: "Saves",',
         '            if let tools = backend.prefixToolsView',
         '            BCDSettingsGroup(title: "Games", footer:')
    # Put everyday support tasks ahead of network and trace settings. The
    # access switch, connection status and privacy warning stay visible.
    live = '            BCDSettingsGroup(title: "Live logs",'
    move('            BCDSettingsGroup(title: "Export")',
         '            BCDSettingsGroup(title: "Diagnostics")', live)
    move('            BCDSettingsGroup(title: "After a crash")',
         '            BCDSettingsGroup(title: "Screenshots",', live)
    move('            BCDSettingsGroup(title: "Screenshots",',
         '            if backend.restartNeeded || backend.crashTuning', live)
    move('            if backend.restartNeeded || backend.crashTuning',
         '        }\n        .sheet(item: $sharing)',
         '            BCDSettingsGroup(title: "Screenshots",')
    source = read(unit)
    start = source.index('                BCDSettingsToggleRow(id: BCDSettingsID.control(.logs, "live-keep-key")')
    preferences = source[start:source.index('                switch backend.liveLogState', start)]
    replace(unit, preferences, "")
    send = '            BCDSettingsGroup(title: "Send a log",'
    replace(unit, send, '            DeckSettingsDisclosure(topic: .logAccess) {\n' + preferences + '            }\n' + send)
    move('            BCDSettingsGroup(title: "Diagnostics")',
         '        }\n        .sheet(item: $sharing)', send)
    for title, topic in (
        ("Diagnostics", "diagnostics"),
        ("Experimental", "rendering"), ("Visual effects (Post-FX)", "effects"),
        ("其他帧生成方式 · Lossless Scaling", "lossless"), ("Memory for games", "allocation"),
        ("Pointer", "pointer"), ("Mouse", "mouse"), ("Keyboard and mouse mode", "mapping"),
    ):
        replace(unit, f'BCDSettingsGroup(title: "{title}"', f'DeckSettingsDisclosure(topic: .{topic}')
    replace(unit, advanced, layout_group + advanced)


def session_help(read, replace):
    # Some input adapters supply their own layout-specific explanation.
    # Only replace the original generic line if that is still present.
    missed = '"A touch that misses every control is the mouse as described above, unless the on-screen controller is shown: then it does nothing (Touches that miss the controls, in this tab, changes that)."'
    if missed in read("BCDGestureHelp"):
        replace("BCDGestureHelp", missed,
                'deckText("显示虚拟手柄时，触碰按键外的区域不会操作鼠标。隐藏手柄或改用键鼠布局后，可在「操控 › 手势与触控外观」中设置触摸模拟鼠标。", '
                '"Touches outside the virtual controller do not move the mouse. After hiding it or switching to a keyboard and mouse layout, adjust touch input under Controls › Gestures & Touch Appearance.")')
    for old, zh, en in (
        ("The menu button is the small round button at the top right. Drag it where it is not in the way: it stays there.",
         "轻点悬浮栏的三横线图标打开菜单。可拖动悬浮栏调整位置。隐藏后，在画面顶部双指按住半秒，再到「推荐」打开悬浮栏。",
         "Tap the three lines on the floating bar to open the menu. Drag the bar to move it. If hidden, hold two fingers at the top for half a second, then use Quick to show it again."),
        ("In the menu: D-pad up and down move, A chooses, left and right change a slider, B goes back, LB and RB change the page.",
         "用方向键上下移动，按 A 选择。调节滑块时，先按 A，再按左右键调整，按 A 完成。按 B 返回。在菜单首页用 LB 和 RB 切换标签。",
         "Move up or down with the D-pad. Press A to select. On a slider, press A, adjust with left or right, then press A to finish. B goes back. LB and RB switch tabs at the top level."),
    ):
        replace("BCDGestureHelp", '"' + old + '"', f'deckText("{zh}", "{en}")')
    replace("BCDGestureHelp",
            '"Game › Keyboard types into the game. Game › Key bar puts Esc, Alt+Tab, Alt+Enter, Win, F1 to F12 and Ctrl, Alt and Shift latches over it."',
            'deckText("在「推荐 › 键盘」中输入文字。「推荐 › 按键栏」提供 Esc、Alt+Tab、Alt+Enter、Win、F1 至 F12 和可锁定的 Ctrl、Alt、Shift。", '
            '"Use Quick › Keyboard to type. Quick › Key bar adds Esc, Alt+Tab, Alt+Enter, Win, F1 to F12 and latching Ctrl, Alt and Shift keys.")')


def game_search(read, replace):
    """Look up a download by its actual target in either UI language."""
    import json
    import re
    from pathlib import Path

    # Use the same source of Steam codes and translated names as the language
    # picker. The requested download can differ from both the saved choice and
    # the installed language. Never infer the target from either of those.
    info = "SwiftSteam/Library/SteamAppInfo"
    source = read(info)
    start = source.index("    static let all: [(code: String, name: String)] = [", source.index("enum SteamLanguage {"))
    end = source.index("\n    ]", start) + len("\n    ]")
    table = source[start:end]
    labels = json.loads((Path(__file__).resolve().parents[1] / "Localization/English.json").read_text())

    def name(match):
        zh = match[1]
        return f', deckText("{zh}", {json.dumps(labels[zh])}, in: language))'

    entries = re.sub(r', "([^"]+)"\)', name, table.split(" = ", 1)[1])
    replace(info, table, '''    static var all: [(code: String, name: String)] { names(in: .current) }

    private static func names(in language: DeckLanguage) -> [(code: String, name: String)] { ''' + entries + r''' }

    static func downloadTitle(_ code: String, in language: DeckLanguage) -> String {
        let name = names(in: language).first { $0.code == code }?.name ?? code.capitalized
        return deckText("下载并使用\(name)", "Download & Use \(name)", in: language)
    }''')
    replace("BCDGamePage", '    var kind: Kind\n    var value: String = ""',
            '    var kind: Kind\n    private(set) var deckSearchAlias: String? = nil\n    var value: String = ""')
    replace("BCDGamePageLive", r'BCDGameSetting(id: "langdownload", title: "下载并使用\(SteamLanguage.name(wanted))", kind: .action,',
            '''BCDGameSetting(id: "langdownload", title: SteamLanguage.downloadTitle(wanted, in: .current), kind: .action,
                                               deckSearchAlias: SteamLanguage.downloadTitle(wanted, in: DeckLanguage.isChinese ? .english : .chinese),''')


def integrate(read, files, replace, section):
    game_search(read, replace)
    layout_focus = '            .bcdTouchFocus(focusPrefix, "layout", radius: 12) { open.toggle() }'
    replace("BCDTouchLayouts", layout_focus, layout_focus + '\n            .preference(key: DeckTouchLayoutExpanded.self, value: open)')
    # Upload signs out of Steam and closes the app on success. As with Quit,
    # dispatch only after an explicit answer, with Cancel focused first.
    replace("BCDSessionLive", 'symbol: "icloud.and.arrow.up", kind: .action(), enabled: !working), at: 0)',
            'symbol: "icloud.and.arrow.up", kind: .action(), enabled: !working, confirm: .deckUploadAndClose), at: 0)')
    replace("BCDSessionLive", '        case "cloud.upload": uploadAndClose(replace: false)\n', '')
    replace("BCDSessionLive", '        case ("cloud.replace", "replace"): uploadAndClose(replace: true)',
            '''        case ("cloud.upload", "upload"): uploadAndClose(replace: false)
        case ("cloud.replace", "replace"): uploadAndClose(replace: true)''')
    # Reuse the engine's exact frame choices on both session tabs. Extract
    # just this section so opening Quick does not scan filters on disk.
    replace("BCDSessionLive", "final class BCDLibraryMenuSource: BCDSessionMenuSource {",
            '''final class BCDLibraryMenuSource: BCDSessionMenuSource, DeckSessionFrameRate, DeckSessionToolbar {
    var deckBarHidden: Bool { !model.deckBar.visible }''')
    replace("BCDSessionLive", '''    private var displaySections: [BCDMenuSection] {
        var out: [BCDMenuSection] = []
        let mode = model.fpsMode''',
            '''    var deckRateSection: BCDMenuSection {
        let mode = model.fpsMode''')
    replace("BCDSessionLive", '        out.append(BCDMenuSection(id: "fps", title: "Frame rate", rows: [',
            '        return BCDMenuSection(id: "fps", title: "Frame rate", rows: [')
    replace("BCDSessionLive", '''        ]))
        if sessionTools {
            let choices = DisplayMode.allCases.map''',
            '''        ])
    }

    private var displaySections: [BCDMenuSection] {
        var out = [deckRateSection]
        if sessionTools {
            let choices = DisplayMode.allCases.map''')
    # Both the in-game selector and the game-specific LUT picker refer
    # to the same import control in global Settings.
    for unit, help_text in (
        ("BCDPostFX", "Import .cube color grading files in Settings › Graphics."),
        ("BCDGamePageLive", "Optional Adobe .cube color grading file imported in Settings › Graphics."),
    ):
        replace(unit, '"' + help_text + '"',
                'deckText("可在「设置 › 推荐 › 图形与显示 › 画面滤镜」中导入 .cube 调色文件。", '
                '"Import .cube color grading files under Settings › Graphics & Display › Visual Effects.")')
    replace("BCDEpic/BCDEpicHostFiles",
            '''static let notStartedWords = "BCD Host stopped before the game started; your Epic sign-in is fine. Press Play to try again, and if it "
        + "happens again, send the log from Settings › Logs."''',
            '''static var notStartedWords: String {
        deckText("游戏启动前，GLaDiOS 的运行进程已停止。Epic 登录正常。请重新启动游戏。若问题再次出现，可从「设置 › 支持 › 日志与诊断」发送日志。",
                 "GLaDiOS Host stopped before the game started. Your Epic sign-in is fine. Press Play to try again. If it happens again, send the log from Settings › Support › Logs & Diagnostics.")
    }''')
    section("BCDMidi/BCDGamePageLiveMidi", '            note: "Many older games play their music as MIDI.',
            '        return BCDGameSettingGroup(id: "sound",',
            '''            note: deckText("部分老游戏使用 MIDI 音乐。GLaDiOS 通过 Apple 合成器和通用 MIDI 音色库播放，仅在播放时占用约 17 至 30 MB 内存。关闭后，这类游戏将听不到 MIDI 音乐。设置在下次启动游戏时生效。全局开关在「设置 › 更多 › 高级设置 › 音频」。",
                           "Some older games use MIDI music. GLaDiOS uses Apple’s synthesizer and a General MIDI sound bank, which take about 17 to 30 MB of memory only while MIDI plays. Turning this off silences MIDI music. The change takes effect the next time you start the game. The global switch is in Settings › More › Advanced Settings › Audio."))
''')
    replace("BCDSessionLive", "info.tip = BCDLiveSession.menuTip", "info.tip = menuTip")
    section("BCDSessionLive", '    static var menuTip: String {', '    func starting(_ action: BCDStartingAction) {',
            '''    private var menuTip: String {
        let touch = model.deckBar.visible
            ? deckText("轻点悬浮栏的三横线图标打开菜单。", "Tap the three lines on the floating bar to open the menu.")
            : deckText("在画面顶部双指按住半秒打开游戏菜单。", "Hold two fingers at the top for half a second to open the game menu.")
        if BCDChordSetting.mode == .holdStart {
            return touch + deckText("也可按 Back + Start 或长按 Start。", " Or press Back + Start or hold Start.")
        }
        if LibraryController.homeHold || BCDChordSetting.mode == .holdGuide {
            return touch + deckText("也可按 Back + Start 或长按 Home。", " Or press Back + Start or hold Home.")
        }
        return touch + deckText("也可按手柄 Back + Start。", " Or press Back + Start on a controller.")
    }

''')
    replace("BCDSessionLive", '"The game menu: the ≡ button beside the game."',
            'deckText("轻点画面旁的 ≡ 打开菜单。", "Tap ≡ beside the screen to open the menu.")')
    for old, zh, en in (
        ("The slots are set on the game's page: Options › Radial menu.",
         "在「游戏选项 › 设置 › 扩展控制 › 轮盘菜单」中设置各个槽位。",
         "Set the slots under Game Options › Settings › More Controls › Radial Menu."),
        ("Macros are set on the game's page: Options › Turbo and macros.",
         "在「游戏选项 › 设置 › 扩展控制 › 连发与宏」中设置宏。",
         "Set macros under Game Options › Settings › More Controls › Turbo and Macros."),
        ("No gesture is bound. Taps, swipes and pinches with several fingers can each run a key or an action: Options › Touch gestures.",
         "尚未绑定手势。可在「游戏选项 › 设置 › 扩展控制 › 触控手势」中为多指轻点、滑动和捏合分配按键或操作。",
         "No gestures are assigned. Assign multi-finger taps, swipes and pinches under Game Options › Settings › More Controls › Touch Gestures."),
    ):
        replace("BCDInputMenu", '"' + old + '"', f'deckText("{zh}", "{en}")')
    replace("BCDSessionLive",
            '''"The game's picture, without the menu, the HUD or the touch controls. It is kept in Files › BCD › Screenshots, and you can send it with a log from Settings › Logs."''',
            '''deckText("只截取游戏画面，保存在「文件 › GLaDiOS › Screenshots」。可在「设置 › 支持 › 日志与诊断」中随日志发送。",
                                "Only the game is captured. Screenshots are saved in Files › GLaDiOS › Screenshots. Send one with a log under Settings › Support › Logs & Diagnostics.")''')
    replace("BCDLauncherView", r"\(spec.companyPossessive) installer", r"\(spec.company) installer")
    # Keep the card menu small and non-destructive. The full game page owns
    # uninstall, file deletion and the associated confirmation questions.
    section("BCDMenu", "        switch details.removal {",
            "        show(BCDMenuContent(title: game.title,", "")
    replace("BCDMenu", '.accessibilityAction(named: "Game menu")',
            '.accessibilityAction(named: "游戏菜单")')
    replace("BCDMenu", "if let game = content.game { BCDGameStatusLine(game: game) }",
            '''if let game = content.game {
                    Label(game.deckState,systemImage:game.deckStatusSymbol)
                        .font(.subheadline).foregroundStyle(game.deckStatusColor)
                }''')
    replace("BCDMenu", '            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)',
            '''            .accessibilityElement(children:.combine).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)''')
    replace("BCDMenu", "            .overlay { if model.isOpen { menu.transition(.opacity) } }",
            '''            .accessibilityElement(children:model.isOpen ? .ignore : .contain)
            .accessibilityHidden(model.isOpen)
            .overlay {
                if model.isOpen {
                    menu.accessibilityElement(children:.contain)
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { model.dismiss() }
                        .transition(.opacity)
                }
            }''')

    replace("BCDGamePageLive", "        for item in BCDDesktopShortcuts.list() {",
            "        let shortcuts = BCDDesktopShortcuts.list()\n        for item in shortcuts {")
    replace("BCDGamePageLive", r"\(BCDDesktopShortcuts.list().count)", r"\(shortcuts.count)")

    unit = "BCDGamePage"

    def patch(old, new):
        replace(unit, old, new)

    # Closing clears programs but lets the automatic choice finish. Reopening
    # the same game gives its fresh scan sole ownership of the pending result.
    live = "BCDGamePageLive"
    replace(live, '    private var resolving = Set<Int>()',
            '''    private var resolving = [Int: UUID]()
    private var programOptions = [Int: Task<[SteamLaunchOption], Never>]()''')
    replace(live, 'if resolving.contains(appID) && entry.steamProgram == nil',
            'if resolving[appID] != nil && entry.steamProgram == nil')
    # Only the metadata belongs to the app ID. Recheck the folder and the
    # selected file after the lookup, including when the result is empty.
    section(live, '              resolving.insert(appID).inserted else { return }',
            '    private func resolved(_ appID: Int) {', r'''              programs[appID] == nil || resolving[appID] == nil else { return }
        let request = UUID()
        resolving[appID] = request
        if programs[appID] == nil { programs[appID] = [] }
        let originalPath = entry.relativePath
        Task { [weak self] in
            defer { self?.resolved(appID, request: request) }
            var metadata: [SteamLaunchOption]?
            while self?.resolving[appID] == request {
                guard let current = self?.entry(for: game), current.startsSteamGameDirectly,
                      current.steamAppID == appID else { return }
                let path = current.relativePath, program = current.steamProgram
                let folder = LibraryModel.drive.appendingPathComponent(path, isDirectory: true)
                let (installed, kept, fromSteam) = await Task.detached(priority: .userInitiated) { [metadata] in
                    let list = SteamDirectStart.programs(in: folder)
                    // The menu is capped and its spelling can differ from the saved path.
                    let kept = program.flatMap { SteamDirectStart.onDisk($0, in: folder, directory: false) }
                    let choice = metadata.flatMap { SteamDirectStart.choose($0, installFolder: folder) }
                    return (list, kept, choice)
                }.value
                guard self?.resolving[appID] == request, var now = self?.entry(for: game),
                      now.startsSteamGameDirectly, now.steamAppID == appID else { return }
                guard now.relativePath == path, now.steamProgram == program else { continue }
                if self?.programs[appID] != nil { self?.programs[appID] = installed }
                if now.steamProgramSource == "choice", kept != nil { return }
                guard let options = metadata else {
                    let query = self?.programOptions[appID] ?? Task { [weak self] in
                        defer { self?.programOptions[appID] = nil }
                        return await SteamOwnedLibrary.shared.launchOptions(appID: appID) ?? []
                    }
                    self?.programOptions[appID] = query
                    let options = await query.value
                    metadata = options
                    continue
                }
                if let fromSteam {
                    now.steamProgram = fromSteam.program
                    now.steamProgramArguments = fromSteam.arguments.isEmpty ? nil : fromSteam.arguments
                    now.steamProgramFolder = fromSteam.folder
                    now.steamProgramSource = "steam"
                } else if kept == nil || path != originalPath {
                    let only = installed.count == 1 ? installed.first : nil
                    now.steamProgram = only
                    now.steamProgramArguments = nil
                    now.steamProgramFolder = nil
                    now.steamProgramSource = only == nil ? nil : "only"
                }
                LibraryModel.shared.save(now)
                LogStore.shared.log("[steam-start] app=\(appID) launch-entries=\(options.count) programs=\(installed.count) source=\(now.steamProgramSource ?? "none")")
                return
            }
        }
    }

''')
    replace(live, '''    private func resolved(_ appID: Int) {
        resolving.remove(appID)
        onChange?()''', '''    private func resolved(_ appID: Int, request: UUID) {
        guard resolving[appID] == request else { return }
        resolving.removeValue(forKey: appID)
        if programs[appID] != nil { onChange?() }''')

    patch('                                achievements:{ achievements=$0 },restoreControls:installButtons)',
          '''                                achievements:{ achievements=$0 },restoreControls:installButtons)
                        .accessibilityHidden(options != nil || model.pending != nil || model.chooser != nil)''')
    patch('        .bcdEdgeBack(when: { canGoBackFromEdge }, perform: backFromEdge)',
          '''        .bcdEdgeBack(when: { canGoBackFromEdge }, perform: backFromEdge)
        .accessibilityAction(.escape) {
            if model.pending != nil { model.answer(false) }
            else if model.chooser != nil { model.chooserBack() }
            else if canGoBackFromEdge { backFromEdge() }
        }''')
    patch('        .sheet(item: $sharing, onDismiss: {',
          '''        .accessibilityHidden(model.pending != nil || model.chooser != nil)
        .accessibilityAddTraits(.isModal)
        .sheet(item: $sharing, onDismiss: {''')
    # Use one question card for the shell and the engine. The original
    # action callbacks and focus identifiers are preserved in DeckMenuSheet.
    section(unit, "/// The answer that deletes or replaces something.", "// MARK: - Options", "")
    patch('focus.focused = new?.question.destructive == true ? "game.ask.no" : "game.ask.yes"',
          'focus.focused = (new?.question.destructive == true || new?.question.defaultCancel == true) ? "game.ask.no" : "game.ask.yes"')
    section("BCDSettingsSections", '                BCDSettingsInfoRow(title: backend.controllerName ??',
            '            }\n        }\n    }\n}\n\n// MARK: - Sections still to come',
            '                DeckControllerReadout(name:backend.controllerName,lines:backend.controllerInput)\n')
    enter='        cover({ [weak self] in self?.hideControllers() }, layer: BCDSettingsModel.controllersLayer)'
    replace("BCDSettings",enter,enter+'\n        focus?.focused = "controllers.done"')
    replace("BCDControllerScreen",'                    .padding(.horizontal, 12).padding(.vertical, 8)',
            '                    .padding(.horizontal, 12).frame(minWidth:44,minHeight:44).contentShape(Rectangle())')
    controller_details(replace,section)

    # Achievements have their own row on DeckDetails. The confirmed reset is
    # already available inside Recommended settings. Keep the Mods condition.
    section(unit, '            // Night round 2026-11-11 (A5 S14;',
            '        }\n        if let tuning = d.tuning', '')
    section(unit, '                rows.append(BCDGameRow(id: "achievements",',
            '                if game.state.isInstalled {', '')
    patch('                           openAchievements: { achievements = BCDAchievementRoute(game) },\n', '')
    patch('    var openAchievements: () -> Void = {}\n', '')
    patch('        var openAchievements: () -> Void\n', '')
    patch('openCompatibility: openCompatibility, openAchievements: openAchievements, openMods: openMods',
          'openCompatibility: openCompatibility, openMods: openMods')

    # Expose only the two row value types to the Swift adapter.
    for name in ('BCDGameRow', 'BCDGameSection'):
        patch('private struct '+name+': Identifiable {', 'struct '+name+': Identifiable {')

    # request reloads the live settings synchronously. Keep the editor's draft
    # when a local text edit did not reach the library. Previews opt out.
    expected = '    func expectedTextValue(_ setting: String, value: String, for game: BCDGame) -> String?'
    setter = '    func set(_ setting: String, to value: String, for game: BCDGame)'
    patch(setter, setter + '\n' + expected)
    default = '    func approveTuning(_ game: BCDGame) {}'
    patch(default, default + '\n' + expected + ' { nil }')
    anchor = "    /// Changes the entry's own fields and saves it."
    replace("BCDGamePageLive", anchor, expected + ''' {
        guard game.store == .local else { return nil }
        if setting == "workdir" { return value.trimmingCharacters(in: .whitespaces) }
        if setting == "arguments" { return LaunchArgumentText.plain(value) }
        guard setting == "title" else { return nil }
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if game.isWindowsDesktop && (name.isEmpty || name == "Desktop") { return "Windows desktop" }
        return name.isEmpty ? nil : name
    }

''' + anchor)
    patch('save: { model.request(.set(id, $0)); backFromSetting(id) }', '''save: { value in
                                        model.request(.set(id, value))
                                        if let current = model.details.setting(id)?.setting, current.locked == nil,
                                           current.value != value, let game = model.game,
                                           let expected = model.backend?.expectedTextValue(id, value: value, for: game),
                                           current.value != expected { return }
                                        backFromSetting(id)
                                    }''')

    # Detail and directory rows can both change action without changing ID.
    patch('                .bcdFocusable(row.focusID, cornerRadius: 14) { if row.enabled { row.run() } }',
          '                .modifier(DeckGameRowFocus(row: row, cornerRadius: 14))')

    patch('    @Published var messages: [String: String] = [:]',
          '''    @Published var messages: [String: String] = [:]
    @Published var deckSearchQuery = ""
    var deckSearchEditing: Bool?
    var deckSearchReturn: DeckGameSearchReturn?''')
    patch('enum BCDGameOptionsPage: Equatable {\n    case main',
          '''enum BCDGameOptionsPage: Hashable {
    static var main: Self { .root(.recommended) }
    case root(DeckGameTab)
    case search(DeckGameTab, String?)
    case quickChoice(String)
    case folder(DeckGameFolder)''')
    patch('    func back(_ details: BCDGameDetails) -> (page: BCDGameOptionsPage, focus: String)? {',
          '''    @MainActor func back(_ model: BCDGamePageModel) -> (page: BCDGameOptionsPage, focus: String)? {
        if let link = model.deckSearchReturn, link.target == self { return (link.origin, link.resultID) }
        let details = model.details, game = model.game
        func owner(_ key:String) -> (BCDGameOptionsPage,String) {
            let plan=BCDGameOptionsList.options(details,game:game).plan
            let page=plan.parent(of:key).map(BCDGameOptionsPage.folder) ?? .root(plan.tab(for:key) ?? .recommended)
            return (page,"game.panel.row."+key)
        }''')
    patch('        case .main: return nil\n        case .group(let id):',
          '''        case .root: return nil
        case .search(let tab, let anchor):
            return (.root(tab), anchor ?? BCDGameOptionsList.firstRow(.root(tab), details, game:game) ?? "game.panel.close")
        case .quickChoice(let id):
            if DeckGameSubmenu.upscaling.contains(id) {
                let shortcut = DeckGameShortcut.upscaling.id
                if let group = details.setting(id)?.group,
                   DeckGameOptions.owner(of: id, in: group) == DeckGameSubmenu.upscaling.id {
                    return (.group(shortcut), "game.panel.row." + id)
                }
                return owner(shortcut)
            }
            return owner("quick." + id)
        case .folder(let folder): return owner(folder.id)
        case .group(let id):
            if id == DeckGameShortcut.upscaling.id { return owner(id) }''')
    patch('            if let parent = details.groups.first(where: { $0.id == id })?.parent { return (.group(parent), "game.panel.row." + id) }',
          '            if let link=DeckGameOptions.parentLink(to:id,in:details) { return (.group(link.group),link.focus) }')
    patch('            return (.main, "game.panel.row.group." + id)', '            return owner("group."+id)')
    patch('            return (.group(group.id), "game.panel.row." + id)',
          '            return (.group(DeckGameOptions.owner(of: id, in: group)), "game.panel.row." + id)')
    patch('            row.value = setting.summary.isEmpty ? nil : setting.summary',
          '''            row.value = setting.summary.isEmpty ? nil : setting.summary
            DeckGameOptions.describe(&row, details: model.details)''')
    for key in ('cloud', 'recommended', 'tuning', 'config'):
        patch('case .'+key+': return (.main, "game.panel.row.'+key+'")',
              'case .'+key+': return owner("'+key+'")')
    patch('case .recommended: return "Recommended settings"', 'case .recommended: return DeckGameOptions.presetsTitle')
    patch('BCDGameRow(id: "recommended", title: "Recommended settings",',
          'BCDGameRow(id: "recommended", title: DeckGameOptions.presetsTitle,')
    assert read(unit).count(".back(model.details)") == 5
    files[unit] = read(unit).replace(".back(model.details)", ".back(model)")
    # Only choices opened from a shortcut return directly to Recommended.
    # The regular editor keeps its category as its parent.
    patch('guard let back = BCDGameOptionsPage.setting(id).back(model)',
          'guard let back = page.back(model)')
    patch('    private func backFromSetting(_ id: String) {', '    private func backFromSetting(_: String) {')
    patch('        if options == .config && page != .config { keepConfigDraft() }',
          '''        if options == .config && page != .config { keepConfigDraft() }
        // A result can point to the very tab which launched the search.
        // Consume its return link once, even when both tabs are identical.
        if case .search = page {
            model.deckSearchReturn = nil
            model.deckSearchEditing = id == nil ? nil : false
            if id == nil { model.deckSearchQuery = "" }
        } else if case .root = page, model.deckSearchReturn?.target != page {
            model.deckSearchReturn = nil
            model.deckSearchQuery = ""
        }''')
    patch('        if options == .config { keepConfigDraft() } else { model.configDraft = nil }',
          '''        if options == .config { keepConfigDraft() } else { model.configDraft = nil }
        model.deckSearchReturn = nil
        model.deckSearchEditing = nil
        model.deckSearchQuery = ""''')
    patch('if case .setting(let id) = page, let setting = model.details.setting(id)?.setting,',
          '''if case .root(let tab) = page {
                let plan = BCDGameOptionsList.options(model.details, game:model.game).plan
                list += plan.tabHints(from: tab) { showOptions(.root($0)) }
                list.append((BCDHint(button: .y, title: DeckGameSearch.hint), {
                    showOptions(.search(plan.visibleTab(tab), focus.focused))
                }))
            }
            if let id = page.choiceID, let setting = model.details.setting(id)?.setting,''')
    patch('case .setting(let id): return model.details.setting(id)?.setting.title ?? "Options"',
          'case .setting(let id), .quickChoice(let id): return model.details.setting(id)?.setting.title ?? deckText("游戏选项", "Game Options")')
    for line in ('if let setting = model.details.setting(id)?.setting {',
                 'guard let setting = details.setting(id)?.setting else { return "game.panel.back" }'):
        patch('case .setting(let id):\n            '+line,
              'case .setting(let id), .quickChoice(let id):\n            '+line)
    # A controller can invoke the registered action twice without SwiftUI
    # recreating the button. Resolve the actual value again at activation.
    patch('row.run = { model.request(.set(id, setting.isOn ? "0" : "1")) }',
          '''row.run = {
                guard let current = model.details.setting(id)?.setting, current.kind == .toggle,
                      current.locked == nil else { return }
                model.request(.set(id, current.isOn ? "0" : "1"))
            }''')
    note = '''            if let note = setting.note {
                Text(note).font(BCDStyle.body(12)).foregroundStyle(BCDStyle.textSoft)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.top, 6)'''
    patch(note, note.replace('setting.note', 'DeckUpscaling.choiceNote(setting)'))
    # Keep the entry point through a preset change, text edit or cancellation.
    for kind in ("choice", "text"):
        anchor = f"        case .{kind}:\n            row.value = setting.summary"
        action = "            row.chevron = true\n            row.run = { show(.setting(id), nil) }"
        updated = anchor + "\n            row.enabled = setting.locked == nil\n"
        updated += action.replace(".setting(id)", "page.editor(for: id)")
        if kind == "choice":
            updated += "\n            DeckUpscaling.describe(&row, setting: setting)"
        patch(anchor + "\n" + action, updated)
    for radius, action in [(10, "run"), (14, "pick")]:
        anchor = f'        .bcdFocusable(id, cornerRadius: {radius}, action: {action})\n        .id(id)'
        patch(anchor, anchor + '.accessibilityIdentifier(id)')
    patch('.accessibilityLabel(choice.label + (choice.value == setting.defaultValue ? ", default" : ""))',
          '.accessibilityLabel(choice.label + (choice.value == setting.defaultValue ? deckText("，默认", ", default") : ""))')
    patch('.accessibilityLabel(on ? "On" : "Off")',
          '.accessibilityLabel(on ? deckText("开", "On") : deckText("关", "Off"))')
    patch('BCDGameConfigPage(game: game, model: model, done: { show(.main, "game.panel.row.config") })',
          '''BCDGameConfigPage(game: game, model: model, done: {
                if let back=page.back(model) { show(back.page,back.focus) }
            }).id(model.configReloadID)''')
    game_config_draft(patch, replace)

    patch('case .main: return "Options"', '''case .root: return "游戏选项"
        case .search: return DeckGameSearch.title
        case .folder(let folder): return folder.title''')
    patch('title: group.title, symbol: group.symbol, detail: group.summary,',
          'title: DeckGameOptions.title(group,in:d), symbol: group.symbol, detail: group.summary,')
    patch('case .group(let id): return model.details.groups.first { $0.id == id }?.title ?? "Options"',
          '''case .group(let id):
            return model.details.deckGroup(id).map { DeckGameOptions.title($0,in:model.details) } ?? "游戏选项"''')
    patch('if let group = model.details.groups.first(where: { $0.id == id }) { groupPage(group) }',
          'if let group = model.details.deckGroup(id) { groupPage(group) }')
    patch('return details.groups.first { $0.id == id }?.settings.first.map',
          'return details.deckGroup(id)?.settings.first.map')
    patch('        case .main:\n            let sections = Self.sections(model.details, game: game, model: model, commands: commands)',
          '''        case .search: EmptyView()
        case .root(let tab):
            let sections = Self.options(model.details,game:game,model:model,commands:commands)
                .root(tab, show: show, row: row)''')
    patch('            sectionViews(sections)\n        case .group(let id):',
          '''            DeckGameDirectory(sections: sections)
        case .folder(let folder):
            let rows=Self.options(model.details,game:game,model:model,commands:commands).contents(folder)
            ForEach(rows) { row in BCDGameRowView(row:row) }
        case .group(let id):''')
    patch('    static func sections(_ details: BCDGameDetails, game: BCDGame?) -> [BCDGameSection] {\n'
          '        sections(details, game: game, model: nil, commands: nil)\n    }',
          '''    static func options(_ details: BCDGameDetails, game: BCDGame?) -> DeckGameOptions {
        options(details,game:game,model:nil,commands:nil)
    }''')
    patch('!BCDGameOptionsList.sections(model.details, game: model.game).isEmpty',
          '!BCDGameOptionsList.options(model.details,game:model.game).plan.tabs.isEmpty')
    patch('case .main: return sections(details, game: game).first?.rows.first?.focusID ?? "game.panel.close"',
          '''case .search: return DeckGameSearch.fieldID
        case .root(let tab):
            let plan=options(details,game:game).plan
            let first=plan.sections(in:plan.visibleTab(tab)).first?.items.first
            return first.map { "game.panel.row."+$0 } ?? "game.panel.close"
        case .folder(let folder):
            return options(details,game:game).contents(folder).first?.focusID ?? "game.panel.back"''')
    # The link and switch share a focus ID. Finish that handoff before a
    # quick reversal can reuse a view whose focus registration was replaced.
    patch('        withAnimation(.easeOut(duration: 0.18)) { options = page }',
          '''        let tuningLink = (page == .tuning && id == nil) || (options == .tuning && id == "game.panel.row.tuning")
        withAnimation(tuningLink ? nil : .easeOut(duration: 0.18)) { options = page }''')
    patch('case .cloud: return "game.panel.row.sync"',
          '''case .cloud:
            switch details.cloud {
            case .off: return "game.panel.row.cloudon"
            case nil, .unsupported, .checking, .moving: return "game.panel.back"
            default: return "game.panel.row.sync"
            }''')
    patch('    private static func sections(_ d: BCDGameDetails, game: BCDGame?, model: BCDGamePageModel?,\n'
          '                                 commands: Commands?) -> [BCDGameSection] {',
          '''    private static func options(_ d: BCDGameDetails, game: BCDGame?, model: BCDGamePageModel?,
                                commands: Commands?) -> DeckGameOptions {''')
    patch('        return list\n    }\n\n    // MARK: A section',
          '        return DeckGameOptions(list.flatMap(\\.rows), details:d)\n    }\n\n    // MARK: A section')
    patch('private struct BCDGameOptionsList: View {',
          'private struct BCDGameOptionsList: View {\n    @Environment(\\.verticalSizeClass) private var panelHeight')
    section(unit, '            header\n            ScrollViewReader { scroller in',
            '        .accessibilityHidden(model.pending != nil || model.chooser != nil)',
          '''            if case .search = page {
                let compact = panelHeight == .compact
                if !compact { header }
                DeckGameSearch(menu: Self.options(model.details, game: game), model: model, origin: page,
                               show: show, compact: compact, close: close)
            } else {
                header
                if case .root(let tab) = page {
                    let plan = Self.options(model.details, game: game).plan
                    DeckOptionTabs(tabs: plan.tabs, selected: plan.visibleTab(tab), prefix: "game.panel.tab.") {
                        show(.root($0), nil)
                    }
                    .padding(.horizontal, 18)
                }
                ScrollViewReader { scroller in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 8) { content }
                            .padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 60)
                            .environment(\\.deckSearchTarget, model.deckSearchReturn?.target == page ? model.deckSearchReturn?.targetID : nil)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onAppear {
                        if let id = focus.focused, model.deckSearchReturn != nil {
                            scroller.scrollTo(id, anchor: .center)
                        }
                    }
                    .onChange(of: focus.focused) { _, id in
                        guard let id, id.hasPrefix(BCDGamePage.panelLayer) else { return }
                        withAnimation(.easeOut(duration: 0.2)) { scroller.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
''')
    # Give the first page room for the common choices above the home
    # indicator. Let the sheet shrink when a software keyboard is visible.
    patch('            Spacer(minLength: m.insets.top + 40)', '            Spacer(minLength: 0)')
    patch('.frame(height: (m.size.height + m.insets.bottom) * 0.8)',
          '.frame(height: (m.size.height + m.insets.bottom) * 0.9)')
    patch('        .ignoresSafeArea(edges: .bottom)\n    }\n\n    private var gone:',
          '        .ignoresSafeArea(.container, edges: .bottom)\n    }\n\n    private var gone:')

    # Keep the panel's back/close controls large and its headings navigable.
    s=read(unit)
    start=s.index("    private var header: some View {",s.index("private struct BCDGameOptionsList: View"))
    end=s.index("    private var title: String {",start)
    header=s[start:end].replace("width: 38, height: 38","width: 44, height: 44")
    header=header.replace("cornerRadius: 19","cornerRadius: 22")
    header=header.replace('            Spacer(minLength: 8)', '''            .accessibilityElement(children:.combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if case .root(let tab) = page {
                DeckGameSearchButton(tab: Self.options(model.details, game: game).plan.visibleTab(tab), show: show)
            }''')
    # BCDFocusable registers the action on appearance. A reused arrow must
    # not retain an earlier page's destination when activated by a controller.
    header=header.replace('.accessibilityLabel("Back")',
                          '.accessibilityLabel("返回上一级").accessibilityIdentifier("game.panel.back").id(page)')
    header=header.replace('.accessibilityLabel("Close Options")','.accessibilityLabel("关闭游戏选项").accessibilityIdentifier("game.panel.close")')
    files[unit]=s[:start]+header+s[end:]
    patch('                Text(section.title)\n                    .font(.system(size: 17, weight: .bold).width(.condensed))',
          '                Text(section.title)\n                    .font(.system(size: 17, weight: .bold).width(.condensed)).accessibilityAddTraits(.isHeader)')
    patch('BCDEyebrow(text: section.title).padding(.top, 10)', 'BCDEyebrow(text: section.title).accessibilityAddTraits(.isHeader).padding(.top, 10)')


def game_config_draft(patch, replace):
    # Keep Back and Cancel in sync with the last edit, even before SwiftUI renders it.
    patch('    @State private var loaded = false', '''    @State private var savedConfig: String?
    @State private var editID = UUID()''')
    patch('    var configDraft: String?', '''    var configDraft: String?
    var configSource: BCDConfigSource?
    var configConflict: BCDConfigConflict?
    var configReloadFailed = false
    var configEditID: UUID?
    @Published private(set) var configReloadID = UUID()

    func beginConfig(_ game: BCDGame) -> String {
        if configDraft == nil {
            configConflict = nil
            configReloadFailed = false
            configSource = backend?.configSource(for: game)
        }
        return configSource?.text ?? backend?.configText(for: game) ?? ""
    }

    func reloadConfig(_ id: UUID, for game: BCDGame) {
        guard let conflict = configConflict, conflict.id == id, configDraft != nil else { return }
        // The file or the selected library entry can change again during confirmation.
        guard let latest = backend?.configSource(for: game), latest != .unreadable else {
            configReloadFailed = true
            messages["configError"] = BCDGameText.configReadFailure
            return
        }
        configReloadFailed = false
        guard latest == conflict.latest else {
            configConflict = BCDConfigConflict(latest: latest)
            messages["configError"] = BCDGameText.configChanged
            return
        }
        configDraft = nil
        configConflict = nil
        configSource = latest
        messages["configError"] = nil
        configEditID = nil
        configReloadID = UUID()
    }''')
    patch('    case saveConfig(String)', '''    case saveConfig(String)
    case reloadConfig(UUID, request: UUID)''')
    patch('        case .uninstall:\n            var frees', '''        case .reloadConfig: return BCDGameText.configReloadQuestion
        case .uninstall:
            var frees''')
    patch('        if let question = action.question(for: game, details: details) {', '''        if case .reloadConfig(let id, _) = action {
            guard pending == nil, configConflict?.id == id, configDraft != nil else { return }
        }
        if let question = action.question(for: game, details: details) {''')
    patch('        case .saveConfig(let text):', '''        case .reloadConfig(let id, _):
            reloadConfig(id, for: game)
        case .saveConfig(let text):''')
    patch('    var action: BCDGameAction\n    var question: BCDGameQuestion', '''    var action: BCDGameAction
    var question: BCDGameQuestion
    var reloadRequest: UUID? {
        if case .reloadConfig(_, let request) = action { return request }
        return nil
    }
    var displayQuestion: BCDGameQuestion {
        reloadRequest == nil ? question : BCDGameText.configReloadQuestion
    }''')
    patch('BCDGameQuestionView(question: asked.question, answerAlternative: { model.answerAlternative() }) { model.answer($0) }',
          '''BCDGameQuestionView(question: asked.displayQuestion, answerAlternative: { model.answerAlternative() }) { yes in
                        guard model.pending?.reloadRequest == asked.reloadRequest else { return }
                        model.answer(yes)
                    }.id(asked.reloadRequest)''')
    patch('                focus.closeLayer(Self.askLayer)', '''                focus.closeLayer(Self.askLayer)
                if case .reloadConfig? = old?.action, options == .config, model.configConflict == nil {
                    focus.focused = "game.panel.save"
                }''')
    patch('TextEditor(text: $draft)', '''TextEditor(text: Binding(get: { draft }, set: { text in
                guard let savedConfig, editID == model.configEditID, model.pending == nil else { return }
                draft = text
                model.configDraft = model.messages["configError"] == nil && text.utf8.elementsEqual(savedConfig.utf8) ? nil : text
            }))''')
    patch('''
                .onChange(of: draft) { _, text in
                    if loaded, text != (model.backend?.configText(for: game) ?? "") { model.configDraft = text }
                }''', '')
    patch('guard !loaded else { return }', 'guard savedConfig == nil else { return }')
    patch('''            draft = model.configDraft ?? model.backend?.configText(for: game) ?? ""
            loaded = true''',
          '''            model.configEditID = editID
            let saved = model.beginConfig(game)
            savedConfig = saved
            if model.messages["configError"] == nil && model.configDraft?.utf8.elementsEqual(saved.utf8) == true {
                model.configDraft = nil
            }
            draft = model.configDraft ?? saved''')

    patch('            if !buttonsOnTop { buttons }', '''            if !buttonsOnTop { buttons }
            if savedConfig != nil && model.configSource != .unreadable {
                DeckConfigCheck(draft: $draft)
            }''')

    # The standalone editor uses Chinese. The bilingual app provides the
    # concrete deckText overload, which observes the current app language.
    anchor = "/// Small words the page uses in several places."
    patch(anchor, r'''enum BCDConfigSource: Equatable, Sendable {
    case unreadable
    case file(URL, path: Data, owner: String?, bytes: Data?)

    var text: String {
        guard case .file(_, _, _, let bytes?) = self else { return "" }
        let bom = "\u{FEFF}".utf8
        return String(decoding: bytes.dropFirst(bytes.starts(with: bom) ? bom.count : 0), as: UTF8.self)
    }
}

struct BCDConfigConflict: Error {
    let id = UUID()
    let latest: BCDConfigSource
}

private func deckText<Text: StringProtocol>(_ chinese: Text, _ english: Text) -> String {
    String(chinese)
}

''' + anchor)
    patch('enum BCDGameText {', '''enum BCDGameText {
    static var configReadFailure: String {
        deckText("无法读取当前配置。草稿已保留，请重试。",
                 "Couldn’t read the current configuration. Your draft is still here. Please try again.")
    }
    static var configChanged: String {
        deckText("配置已在别处更改。草稿已保留。请先复制要保留的内容，再重新载入或取消编辑。",
                 "The configuration changed elsewhere. Your draft is still here. Copy your edits before reloading or cancelling.")
    }
    static var configReload: String { deckText("重新载入…", "Reload…") }
    static var configReloadQuestion: BCDGameQuestion {
        BCDGameQuestion(title: deckText("放弃草稿并重新载入？", "Discard your draft and reload?"),
                        message: deckText("这会读取当前配置。取消可继续编辑草稿。",
                                          "This loads the current configuration. Cancel to keep editing your draft."),
                        confirm: deckText("放弃草稿", "Discard Draft"), destructive: true)
    }
    static var configSaveFailure: String {
        deckText("配置保存失败。草稿已保留，请重试。",
                 "Couldn’t save the configuration. Your draft is still here. Please try again.")
    }''')

    # The preview keeps its in-memory save. The live editor verifies the exact
    # file, distinguishing a successful deletion from a failed read.
    save = '    func saveConfig(_ text: String, for game: BCDGame)'
    snapshot = '    func configSource(for game: BCDGame) -> BCDConfigSource?'
    checked = '    func saveConfigChecked(_ text: String, for game: BCDGame, source: inout BCDConfigSource?) throws'
    patch(save, save + '\n' + snapshot + '\n' + checked)
    patch('extension BCDGameDetailBackend {', 'extension BCDGameDetailBackend {\n' +
          snapshot + ' { nil }\n' + checked + ' { saveConfig(text, for: game) }')
    replace('BCDGamePageLive', save + ''' {
        guard let entry = entry(for: game) else { return }
        let profile = GameProfile(windowsPath: entry.windowsPath)
        if profile.text != text { profile.text = text }''', save + ''' {
        var source = configSource(for: game)
        try? saveConfigChecked(text, for: game, source: &source)
    }

''' + snapshot + ''' {
        guard let entry = entry(for: game), let url = GameProfile(windowsPath: entry.windowsPath).url else { return .unreadable }
        return configSource(url, entry: entry)
    }

    // Steam can synthesize a fresh UUID for each lookup before the first library save.
    private func configSource(_ url: URL, entry: LibraryEntry) -> BCDConfigSource {
        let known = LibraryModel.shared.entries.contains { $0.id == entry.id }
        let bytes: Data?
        do { bytes = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { bytes = nil }
        catch { return .unreadable }
        if let bytes, String(data: bytes, encoding: .utf8) == nil { return .unreadable }
        return .file(url, path: Data(entry.windowsPath.utf8),
                     owner: known ? String(describing: entry.id) : nil, bytes: bytes)
    }

''' + checked + r''' {
        guard let entry = entry(for: game) else { throw CocoaError(.fileNoSuchFile) }
        let profile = GameProfile(windowsPath: entry.windowsPath)
        guard let url = profile.url else { throw CocoaError(.fileWriteUnknown) }
        let current = configSource(url, entry: entry)
        guard case .file(_, let path, let owner, let previous) = current else { throw CocoaError(.fileReadUnknown) }
        guard source == current else { throw BCDConfigConflict(latest: current) }
        let clear = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let expected: Data? = clear ? nil : Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
        if previous != expected && (clear || !current.text.utf8.elementsEqual(text.utf8)) {
            profile.text = text
            let written = BCDConfigSource.file(url, path: path, owner: owner, bytes: expected)
            guard configSource(url, entry: entry) == written else { throw CocoaError(.fileWriteUnknown) }
            // A later library save can fail after the file itself was written.
            source = written
        }''')
    patch('            backend?.saveConfig(text, for: game)', '''            do {
                guard let backend else { throw CocoaError(.fileWriteUnknown) }
                var source = configSource
                defer { configSource = source }
                try backend.saveConfigChecked(text, for: game, source: &source)
            } catch {
                configReloadFailed = false
                configConflict = error as? BCDConfigConflict
                configDraft = text
                messages["config"] = nil
                messages["configError"] = configConflict == nil ? BCDGameText.configSaveFailure : BCDGameText.configChanged
                return
            }
            configConflict = nil
            configDraft = nil
            messages["configError"] = nil''')
    patch('            if buttonsOnTop { buttons }', '''            if model.configConflict != nil {
                Text(verbatim: model.configReloadFailed ? BCDGameText.configReadFailure : BCDGameText.configChanged).font(BCDStyle.body(13)).foregroundStyle(BCDGameColors.amber)
                    .fixedSize(horizontal: false, vertical: true)
                let reload = {
                    // The controller retains the first action until the button disappears.
                    guard editID == model.configEditID, let conflict = model.configConflict else { return }
                    model.request(.reloadConfig(conflict.id, request: UUID()))
                }
                Button(action: reload) { Text(verbatim: BCDGameText.configReload) }
                    .buttonStyle(BCDOutlineButtonStyle())
                    .bcdFocusable("game.panel.config.reload", cornerRadius: 25, action: reload)
            } else if model.messages["configError"] != nil {
                // Resolve again if the language changes while the draft stays open.
                Text(verbatim: BCDGameText.configSaveFailure).font(BCDStyle.body(13)).foregroundStyle(BCDGameColors.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if buttonsOnTop { buttons }''')
    patch('''        model.request(.saveConfig(draft))
        model.configDraft = nil
        done()''', '''        guard editID == model.configEditID, model.pending == nil else { return }
        // The file may have changed since opening. Compare bytes so a change in
        // Unicode spelling still saves, and keep failed drafts eligible for retry.
        if model.configDraft == nil,
           draft.utf8.elementsEqual((savedConfig ?? "").utf8) || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.configEditID = nil
            done()
            return
        }
        model.request(.saveConfig(model.configDraft ?? draft))
        guard model.configDraft == nil else { return }
        model.configEditID = nil
        done()''')
    patch('''    private func cancel() {
        model.configDraft = nil''', '''    private func cancel() {
        guard editID == model.configEditID, model.pending == nil else { return }
        model.configEditID = nil
        model.configConflict = nil
        model.messages["configError"] = nil
        model.configDraft = nil''')
    patch('''        if let draft = model.configDraft { model.request(.saveConfig(draft)) }
        model.configDraft = nil''', '''        guard model.pending == nil else { return }
        if let draft = model.configDraft { model.request(.saveConfig(draft)) }
        if model.configDraft == nil {
            model.configEditID = nil
            model.configSource = nil
        }''')
    patch('        if options == .config && page != .config { keepConfigDraft() }',
          '''        if options == .config && page != .config {
            keepConfigDraft()
            guard model.configDraft == nil else { return }
        }''')
    patch('        if options == .config { keepConfigDraft() } else { model.configDraft = nil }',
          '''        if options == .config {
            if model.game != nil {
                keepConfigDraft()
                if visible && model.configDraft != nil { return }
            }
            // A temporarily missing game closes its panel, not the draft in this model.
            if model.pending?.reloadRequest != nil { model.answer(false) }
            model.configEditID = nil
        }''')


def controller_details(replace,section):
    screen="BCDControllerScreen"
    section(screen,"    private var summary: String {","    // MARK: Connected",r'''    private var summary: String {
        guard hub.isOn else { return "已暂停读取手柄" }
        return "\(hub.pads.count) 个手柄 · XInput \(hub.xinput ? "开" : "关") · 键鼠映射\(hub.mapping ? "开" : "关")"
    }

''')
    # Actions stay registered while the controls remain on screen. A second
    # press must use the live value, including after a change made by touch.
    for key in ("isOn","mapping"):
        replace(screen,"isOn: hub."+key+")","isOn: { hub."+key+" })")
    replace(screen,"note: String?, isOn: Bool,","note: String?, isOn: @escaping () -> Bool,")
    replace(screen,"Toggle(isOn: Binding(get: { isOn }, set: set))","Toggle(isOn: Binding(get:isOn,set:set))")
    replace(screen,'        .padding(.vertical, 2)\n        .bcdFocusable(id, cornerRadius: 12) { set(!isOn) }',
            '        .frame(minHeight:44)\n        .bcdFocusable(id, cornerRadius: 12) { set(!isOn()) }')

    unit="BCDPlayersViews"
    replace("BCDPlayers","var title: String { BCDPlayerSlots.title(slot) }",r'var title: String { "玩家 \(slot + 1)" }')
    replace(unit,'minHeight: 36)', 'minHeight: 44)')
    replace(unit,'.frame(minHeight: 34)', '.frame(minWidth:44,minHeight:44)')
    replace(unit,'.bcdFocusable(id, cornerRadius: 17, action: action)',
            '.bcdFocusable(id,cornerRadius:22,action:action).id(id)')
    replace(unit,r'Text("P\(row.slot + 1)")',r'Text("P\(row.slot + 1)").accessibilityHidden(true)')
    replace(unit,'chip(BCDPlayerWords.rumble(row.rumble),',r'chip("\(row.rumble)%",')
    replace(unit,'if listening { model.actions?.cancelAssign() } else { model.actions?.beginAssign(slot: row.slot) }\n                }',
            r'''if model.listening==row.slot { model.actions?.cancelAssign() }
                    else { model.actions?.beginAssign(slot:row.slot) }
                }
                .accessibilityLabel(Text(verbatim:listening ? "取消为\(row.title)分配手柄" : "为\(row.title)分配手柄"))''')
    replace(unit,'model.actions?.setRumble(slot: row.slot, percent: Self.nextRumble(after: row.rumble))\n                }',
            r'''guard let current=model.rows.first(where:{ $0.slot==row.slot }) else { return }
                    model.actions?.setRumble(slot:row.slot,percent:Self.nextRumble(after:current.rumble))
                }
                .accessibilityLabel(Text(verbatim:"\(row.title)的振动强度"))
                .accessibilityValue(Text(verbatim:"\(row.rumble)%"))''')
    replace(unit,'chip(BCDPlayerSlots.title(model.touchSlot), id: "controllers.players.touch")',
            r'chip("玩家 \(model.touchSlot+1)", id: "controllers.players.touch")')
    replace(unit,'model.actions?.setTouchPlayer(slot: (model.touchSlot + 1) % BCDPlayerSlots.count)\n            }',
            r'''model.actions?.setTouchPlayer(slot: (model.touchSlot + 1) % BCDPlayerSlots.count)
            }
            .accessibilityLabel("触控对应的玩家")
            .accessibilityValue(Text(verbatim:"玩家 \(model.touchSlot+1)"))''')
