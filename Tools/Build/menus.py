"""Adapt the engine's presentation models without changing game actions or storage."""


def integrate(read, files, replace, section):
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

    # The focus handler lives as long as the row ID. Keep its action current
    # when the switch changes or a temporarily disabled row becomes available.
    patch('    let row: BCDGameRow\n',
          '''    let row: BCDGameRow
    @State private var controllerAction: (() -> Void)?
''')
    patch('                .bcdFocusable(row.focusID, cornerRadius: 14) { if row.enabled { row.run() } }',
          '''                .bcdFocusable(row.focusID, cornerRadius: 14) { controllerAction?() }
                .onChange(of: [row.toggle, row.enabled], initial: true) {
                    controllerAction = row.enabled ? row.run : nil
                }''')

    patch('enum BCDGameOptionsPage: Equatable {\n    case main',
          'enum BCDGameOptionsPage: Equatable {\n    case main\n    case folder(DeckGameFolder)')
    patch('    func back(_ details: BCDGameDetails) -> (page: BCDGameOptionsPage, focus: String)? {',
          '''    @MainActor func back(_ details: BCDGameDetails, game:BCDGame?) -> (page: BCDGameOptionsPage, focus: String)? {
        func owner(_ key:String) -> (BCDGameOptionsPage,String) {
            let plan=BCDGameOptionsList.options(details,game:game).plan
            let page=plan.parent(of:key).map(BCDGameOptionsPage.folder) ?? .main
            return (page,"game.panel.row."+key)
        }''')
    patch('        case .main: return nil\n        case .group(let id):',
          '''        case .main: return nil
        case .folder(let folder): return (.main,"game.panel.row."+folder.id)
        case .group(let id):''')
    patch('            if let parent = details.groups.first(where: { $0.id == id })?.parent { return (.group(parent), "game.panel.row." + id) }',
          '            if let link=DeckGameOptions.parentLink(to:id,in:details) { return (.group(link.group),link.focus) }')
    patch('            return (.main, "game.panel.row.group." + id)', '            return owner("group."+id)')
    for key in ('tuning', 'config'):
        patch('case .'+key+': return (.main, "game.panel.row.'+key+'")',
              'case .'+key+': return owner("'+key+'")')
    assert read(unit).count(".back(model.details)") == 5
    files[unit] = read(unit).replace(".back(model.details)", ".back(model.details,game:model.game)")
    patch('BCDGameConfigPage(game: game, model: model, done: { show(.main, "game.panel.row.config") })',
          '''BCDGameConfigPage(game: game, model: model, done: {
                if let back=page.back(model.details,game:game) { show(back.page,back.focus) }
            })''')
    game_config_draft(patch, replace)

    patch('case .main: return "Options"', '''case .main: return "游戏选项"
        case .folder(let folder): return folder.title''')
    patch('title: group.title, symbol: group.symbol, detail: group.summary,',
          'title: DeckGameOptions.title(group,in:d), symbol: group.symbol, detail: group.summary,')
    patch('case .group(let id): return model.details.groups.first { $0.id == id }?.title ?? "Options"',
          '''case .group(let id):
            return model.details.groups.first { $0.id==id }.map { DeckGameOptions.title($0,in:model.details) } ?? "游戏选项"''')
    patch('            let sections = Self.sections(model.details, game: game, model: model, commands: commands)',
          '''            let sections = Self.options(model.details,game:game,model:model,commands:commands)
                .root { show(.folder($0),nil) }''')
    patch('            sectionViews(sections)\n        case .group(let id):',
          '''            sectionViews(sections)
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
          '!BCDGameOptionsList.options(model.details,game:model.game).plan.sections.isEmpty')
    patch('case .main: return sections(details, game: game).first?.rows.first?.focusID ?? "game.panel.close"',
          '''case .main:
            let first=options(details,game:game).plan.sections.first?.items.first
            return first.map { "game.panel.row."+$0 } ?? "game.panel.close"
        case .folder(let folder):
            return options(details,game:game).contents(folder).first?.focusID ?? "game.panel.back"''')
    # The link and switch share a focus ID. Finish that handoff before a
    # quick reversal can reuse a view whose focus registration was replaced.
    patch('        withAnimation(.easeOut(duration: 0.18)) { options = page }',
          '''        let tuningLink = (page == .tuning && id == nil) || (options == .tuning && id == "game.panel.row.tuning")
        withAnimation(tuningLink ? nil : .easeOut(duration: 0.18)) { options = page }''')
    patch('    private static func sections(_ d: BCDGameDetails, game: BCDGame?, model: BCDGamePageModel?,\n'
          '                                 commands: Commands?) -> [BCDGameSection] {',
          '''    private static func options(_ d: BCDGameDetails, game: BCDGame?, model: BCDGamePageModel?,
                                commands: Commands?) -> DeckGameOptions {''')
    patch('        return list\n    }\n\n    // MARK: A section',
          '        return DeckGameOptions(list.flatMap(\\.rows))\n    }\n\n    // MARK: A section')

    # Keep the panel's back/close controls large and its headings navigable.
    s=read(unit)
    start=s.index("    private var header: some View {",s.index("private struct BCDGameOptionsList: View"))
    end=s.index("    private var title: String {",start)
    header=s[start:end].replace("width: 38, height: 38","width: 44, height: 44")
    header=header.replace("cornerRadius: 19","cornerRadius: 22")
    header=header.replace('            Spacer(minLength: 8)', '''            .accessibilityElement(children:.combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)''')
    header=header.replace('.accessibilityLabel("Back")','.accessibilityLabel("返回上一级")')
    header=header.replace('.accessibilityLabel("Close Options")','.accessibilityLabel("关闭游戏选项")')
    files[unit]=s[:start]+header+s[end:]
    patch('                Text(section.title)\n                    .font(.system(size: 17, weight: .bold).width(.condensed))',
          '                Text(section.title)\n                    .font(.system(size: 17, weight: .bold).width(.condensed)).accessibilityAddTraits(.isHeader)')
    patch('BCDEyebrow(text: section.title).padding(.top, 10)', 'BCDEyebrow(text: section.title).accessibilityAddTraits(.isHeader).padding(.top, 10)')


def game_config_draft(patch, replace):
    # Keep Back and Cancel in sync with the last edit, even before SwiftUI renders it.
    patch('    @State private var loaded = false', '    @State private var savedConfig: String?')
    patch('TextEditor(text: $draft)', '''TextEditor(text: Binding(get: { draft }, set: { text in
                guard let savedConfig else { return }
                draft = text
                model.configDraft = model.messages["configError"] == nil && text == savedConfig ? nil : text
            }))''')
    patch('''
                .onChange(of: draft) { _, text in
                    if loaded, text != (model.backend?.configText(for: game) ?? "") { model.configDraft = text }
                }''', '')
    patch('guard !loaded else { return }', 'guard savedConfig == nil else { return }')
    patch('''            draft = model.configDraft ?? model.backend?.configText(for: game) ?? ""
            loaded = true''',
          '''            let saved = model.backend?.configText(for: game) ?? ""
            savedConfig = saved
            if model.messages["configError"] == nil && model.configDraft == saved { model.configDraft = nil }
            draft = model.configDraft ?? saved''')

    # The standalone editor uses Chinese. The bilingual app provides the
    # concrete deckText overload, which observes the current app language.
    anchor = "/// Small words the page uses in several places."
    patch(anchor, '''private func deckText<Text: StringProtocol>(_ chinese: Text, _ english: Text) -> String {
    String(chinese)
}

''' + anchor)
    patch('enum BCDGameText {', '''enum BCDGameText {
    static var configSaveFailure: String {
        deckText("配置保存失败。草稿已保留，请重试。",
                 "Couldn’t save the configuration. Your draft is still here. Please try again.")
    }''')

    # The preview keeps its in-memory save. The live editor verifies the exact
    # file, distinguishing a successful deletion from a failed read.
    save = '    func saveConfig(_ text: String, for game: BCDGame)'
    checked = '    func saveConfigChecked(_ text: String, for game: BCDGame) throws'
    patch(save, save + '\n' + checked)
    patch('extension BCDGameDetailBackend {', 'extension BCDGameDetailBackend {\n' +
          checked + ' { saveConfig(text, for: game) }')
    replace('BCDGamePageLive', save + ''' {
        guard let entry = entry(for: game) else { return }
        let profile = GameProfile(windowsPath: entry.windowsPath)
        if profile.text != text { profile.text = text }''', save + ''' {
        try? saveConfigChecked(text, for: game)
    }

''' + checked + r''' {
        guard let entry = entry(for: game) else { throw CocoaError(.fileNoSuchFile) }
        let profile = GameProfile(windowsPath: entry.windowsPath)
        guard let url = profile.url else { throw CocoaError(.fileWriteUnknown) }
        func contents() throws -> Data? {
            do { return try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        }
        let clear = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let expected: Data? = clear ? nil : Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
        let previous = try contents()
        if let previous, String(data: previous, encoding: .utf8) == nil {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        // String(contentsOf:encoding:) hides one leading UTF-8 BOM from the editor.
        let bom = "\u{FEFF}".utf8
        let unchanged = previous.map { data in
            data.dropFirst(data.starts(with: bom) ? bom.count : 0).elementsEqual(text.utf8)
        } ?? false
        if previous != expected && (clear || !unchanged) {
            profile.text = text
            guard try contents() == expected else { throw CocoaError(.fileWriteUnknown) }
        }''')
    patch('            backend?.saveConfig(text, for: game)', '''            do {
                guard let backend else { throw CocoaError(.fileWriteUnknown) }
                try backend.saveConfigChecked(text, for: game)
            } catch {
                configDraft = text
                messages["config"] = nil
                messages["configError"] = BCDGameText.configSaveFailure
                return
            }
            configDraft = nil
            messages["configError"] = nil''')
    patch('            if buttonsOnTop { buttons }', '''            if model.messages["configError"] != nil {
                // Resolve again if the language changes while the draft stays open.
                Text(verbatim: BCDGameText.configSaveFailure).font(BCDStyle.body(13)).foregroundStyle(BCDGameColors.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if buttonsOnTop { buttons }''')
    patch('''        model.request(.saveConfig(draft))
        model.configDraft = nil
        done()''', '''        // The file may have changed since opening. Compare bytes so a change in
        // Unicode spelling still saves, and keep failed drafts eligible for retry.
        if model.configDraft == nil,
           draft.utf8.elementsEqual((savedConfig ?? "").utf8) || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            done()
            return
        }
        model.request(.saveConfig(draft))
        guard model.configDraft == nil else { return }
        done()''')
    patch('''    private func cancel() {
        model.configDraft = nil''', '''    private func cancel() {
        model.messages["configError"] = nil
        model.configDraft = nil''')
    patch('''        if let draft = model.configDraft { model.request(.saveConfig(draft)) }
        model.configDraft = nil''', '''        if let draft = model.configDraft { model.request(.saveConfig(draft)) }''')
    patch('        if options == .config && page != .config { keepConfigDraft() }',
          '''        if options == .config && page != .config {
            keepConfigDraft()
            guard model.configDraft == nil else { return }
        }''')
    patch('        if options == .config { keepConfigDraft() } else { model.configDraft = nil }',
          '''        if options == .config, model.game != nil {
            keepConfigDraft()
            if visible && model.configDraft != nil { return }
        } else { model.configDraft = nil }''')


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
