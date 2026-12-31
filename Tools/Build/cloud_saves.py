# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Connect the game's cloud readout to the existing comparison, transfer and Play paths."""


def integrate(read, files, replace, section):
    page = 'BCDGamePage'
    live = 'BCDGamePageLive'
    replace(page, 'configure:{ openOptions(.main) },',
            'configure:{ openOptions(.main) },\n                                cloudSaves:{ openOptions(.cloudShortcut) },')
    # The same cloud page is reached from two places. Back should undo one step in each.
    replace(page, '    case cloud\n    case recommended', '    case cloud, cloudShortcut\n    case recommended')
    replace(page, '        case .cloud: return owner("cloud")',
            '        case .cloud: return owner("cloud")\n        case .cloudShortcut: return nil')
    for tail in [' return "Cloud saves"', '\n            if let cloud = model.details.cloud',
                 '\n            switch details.cloud']:
        replace(page, '        case .cloud:' + tail, '        case .cloud, .cloudShortcut:' + tail)
    # A shortcut has a close button but no parent options page or Back arrow.
    replace(page, 'case nil, .unsupported, .checking, .moving: return "game.panel.back"',
            'case nil, .unsupported, .checking, .moving: return page == .cloudShortcut ? "game.panel.close" : "game.panel.back"')
    # Turning off Epic Cloud while in the panel can remove the button that opened it.
    replace(page, '        focus.closeLayer(Self.panelLayer)\n        model.showSettings(false)',
            '''        focus.closeLayer(Self.panelLayer)
        model.showSettings(false)
        if focus.focused == "game.cloud", model.details.deckCloudStatus == nil { focus.focused = "game.main" }''')
    # The conflict is already actionable below Play. Do not send the player back to Options.
    section(page, '            if case .differ(let count)? = details.cloud {',
            '            if let note = details.storeNote', '')

    # A debounce starves during a run of fast transfers. Keep the other expensive
    # metadata refreshes debounced. Read the new values *after* @Published's willSet.
    replace(live, '            steam.$cloud.dropFirst().map { _ in () }.eraseToAnyPublisher(),\n', '')
    replace(live, "            storeCloudChanges,   // build 632: a sync of another store's cloud saves moved on\n", '')
    # The backend already disposes its subscriptions in leave(). Filter by
    # the viewed game before throttling so background games cannot starve it.
    replace(live, '    func opened(_ game: BCDGame) {', '''    func opened(_ game: BCDGame) {
        let cloudChanges = appID(game).map { SteamOwnedLibrary.shared.$cloud.deckCloudChanges(for: $0) }
            ?? storeCloudChanges(game)
        cloudChanges?.sink { [weak self] in self?.onChange?() }.store(in: &watching)''')
    replace('BCDEpic/BCDGamePageLiveCloud',
            '''    var storeCloudChanges: AnyPublisher<Void, Never> {
        BCDEpicCloud.shared.$states.dropFirst().map { _ in () }.eraseToAnyPublisher()
    }''', '''    func storeCloudChanges(_ game: BCDGame) -> AnyPublisher<Void, Never>? {
        guard let app = storeCloudApp(game) else { return nil }
        return BCDEpicCloud.shared.$states.deckCloudChanges(for: app)
    }''')
    epic_progress(read, files, replace, section)
    launch(replace, section)


def epic_progress(read, files, replace, section):
    core = 'BCDEpic/BCDEpicCloudCore'
    engine = 'BCDEpic/BCDEpicCloud'
    page = 'BCDEpic/BCDGamePageLiveCloud'
    replace(core, '    var phase = Phase.idle', '''    var phase = Phase.idle
    var partsDone = 0, partsTotal = 0''')
    # Count the network objects, not the number of saves in the snapshot. A
    # single chunk can contain several saves and one save can span many chunks.
    for phase in ('downloading', 'uploading'):
        replace(engine, '        update(app) { $0.phase = .' + phase + ' }',
                '        update(app) { $0.phase = .' + phase + '; $0.partsDone = 0; $0.partsTotal = 0 }')
    # Preserve both calls, including the engine's account and session checks.
    marker = 'transport: looked.context.transport, validate: { [self] in'
    source = read(engine)
    if source.count(marker) != 2:
        raise ValueError('Expected an Epic cloud upload and download')
    files[engine] = source.replace(marker, '''transport: looked.context.transport, progress: { [self] done, total in
                guard looked.context.generation == generation,
                      let phase = states[app]?.phase, phase == .downloading || phase == .uploading else { return }
                update(app) { $0.partsDone = done; $0.partsTotal = total }
            }, validate: { [self] in''')
    section(page, '        case .downloading: d.cloud = .moving(', '        case .unsupported:',
            '        case .downloading, .uploading: d.cloud = state.deckTransfer\n')
    # Do not describe Epic transport parts as save files in the original menu.
    section('BCDGamePage', '        case .moving(let up, let done, let total): return up ?',
            '        case .synced(let matching):', '''        case .moving: return DeckCloudStatus(self, names: names)?.detail ?? ""
''')
    section('BCDGamePage', '        case .moving(let up, let done, let total):\n            return up ?',
            '        case .synced(let matching):', '''        case .moving: return summary(names)
''')


def launch(replace, section):
    store, front, page = 'BCDLiveStore', 'BCDLiveFrontEnd', 'BCDGamePageLive'
    replace(store, '    static let shared = BCDLiveStore()',
            '    static let shared = BCDLiveStore()\n    let deckCloud = DeckCloudLaunch()')
    replace(store, '        guard !starting, library.current == nil else { return }',
            '''        guard !starting, library.current == nil,
              deckCloud.prepare(game, retry: { [weak self] in self?.play(game) }) else { return }''')
    # Reuse the same status projection as the page, without enumerating settings or files.
    replace(page, '    private func cloud(_ appID: Int, into d: inout BCDGameDetails) {',
            '    static func deckSteamCloud(_ appID: Int, into d: inout BCDGameDetails) {')
    # Steam's own Play policy permits the first launch when no save folders
    # exist yet. Retain its diagnostic in Options without a false error under Play.
    replace(page, 'if SteamOwnedLibrary.cloudEnabled { cloud(id, into: &d) }',
            '''if SteamOwnedLibrary.cloudEnabled {
                Self.deckSteamCloud(id, into: &d)
                if !settings, case .failed? = d.cloud, SteamOwnedLibrary.cloudPlayCheck,
                   LibraryModel.shared.current == nil, steam.cloudHold(id) == nil { d.cloud = nil }
            }''')
    replace('BCDEpic/BCDGamePageLiveCloud', '        d.cloudNames = .epic',
            '''        Self.deckEpicCloud(app, entry, into: &d)
    }

    static func deckEpicCloud(_ app: String, _ entry: LibraryEntry, into d: inout BCDGameDetails) {
        d.cloudNames = .epic''')
    replace('BCDEpic/BCDEpicCloud', '    private var busy = Set<String>()',
            '    @Published private(set) var busy = Set<String>()')
    dock = '        guard cloudClear(game.id, name: dockTitle, retry: { startDock(game, compactPool: compactPool, profile: originalProfile) }) else { return }'
    replace('ContentView', dock, dock + '\n        BCDLiveStore.shared.deckCloud.ready(game.id, name: dockTitle)')
    replace('ContentView', '        startLibraryEntry(entry)\n    }',
            '''        if let id = entry.steamAppID { BCDLiveStore.shared.deckCloud.ready(id, name: entry.title) }
        startLibraryEntry(entry)
    }''')
    # A fast launch can replace the library before it paints the result. Use the
    # existing tip slot for the same title's status on the first launch frames.
    tip = '            if info.failure == nil && !info.tip.isEmpty {'
    replace('BCDStartingScreen', tip, '''            if info.failure == nil, let status = info.game.deckLaunchSaves {
                DeckCloudSaves(status: status).frame(maxWidth: pad ? 460 : 380)
            } else if info.failure == nil && !info.tip.isEmpty {''')
    replace(front, '            .onChange(of: scenePhase) { _, phase in',
            '''            .onChange(of: live.sheet != nil) { _, shown in
                if shown && live.deckCloud.epicGame != nil { live.deckCloud.clear() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { live.deckCloud.clear() }''')
    replace(front, '        switch name {',
            '''        if name == "back", live.deckCloud.epicGame != nil, live.sheet == nil, !systemMenu.isOpen {
            live.deckCloud.clear()
            return
        }
        switch name {''')
    # A system alert gets the current count. The controller card can also
    # update while it is open, without replacing the prompt or moving focus.
    section('ContentView', '            return .init(appID: appID, kind: .syncing, title: ',
            '        case .unchecked(let why):', r'''            return .init(appID: appID, kind: .syncing,
                title: deckText("启动前同步 Steam 云存档", "Sync Steam Cloud before launch"),
                message: deckText("如果在同步完成前启动《\(name)》，可能会加载较早的存档。",
                                  "Starting before \(name)'s saves finish syncing may load an older save."))
''')
    replace('BCDMenu', '    var message: String? = nil',
            '    var message: String? = nil\n    var cloudAppID: Int? = nil')
    message = '                if let message = content.message {'
    replace('BCDMenu', message, '''                #if !IDECK_PREVIEW
                if let appID = content.cloudAppID { DeckSteamCloudPrompt(appID: appID) }
                #endif
''' + message)
    replace('ContentView', 'Text(notice.message)', 'Text(notice.deckMessage)')
    replace(front, 'items: items, message: notice.message,',
            'items: items, message: notice.message,\n                                           cloudAppID: notice.kind == .syncing ? notice.appID : nil,')
    section(front, '    /// "Sync first" in the Steam Cloud question',
            '    /// Duo prompts share', '''    @ViewBuilder private var cloudWaitNote: some View {
        if library.current == nil, library.cloudNotice == nil, library.error == nil {
            Group {
                if let appID = steam.cloudWaitingFor, let progress = DeckCloudLaunch.steamProgress(appID, waiting: true) {
                    let name = steam.game(appID)?.catalogName ??
                        BCDSteamNames.title(appID, SteamGamesModel.shared.games.first { $0.id == appID }?.name ?? deckText("本游戏", "This game"), nil)
                    DeckCloudLaunchNote(game: name, status: progress)
                } else if let game = live.deckCloud.epicGame {
                    DeckEpicLaunchNote(app: game.app, name: game.name, cancel: live.deckCloud.clear)
                } else if let result = live.deckCloud.result {
                    DeckCloudLaunchNote(game: result.name, status: result.status)
                }
            }
            .padding(.bottom, 64)
        }
    }

''')
