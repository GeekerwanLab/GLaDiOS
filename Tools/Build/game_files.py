"""Use the existing Wine session and store lifecycle for single-use EXEs."""


def documents(info):
    """Open documents via the main app, including with a Personal Team."""
    info["LSSupportsOpeningDocumentsInPlace"] = True
    info.setdefault("UTImportedTypeDeclarations", []).append({
        "UTTypeIdentifier": "org.vcdiff.patch",
        "UTTypeDescription": "VCDIFF binary patch",
        "UTTypeConformsTo": ["public.data"],
        "UTTypeTagSpecification": {"public.filename-extension": ["vcdiff", "xdelta", "xdelta3"]},
    })
    info.setdefault("CFBundleDocumentTypes", []).append({
        "CFBundleTypeName": "GLaDiOS game files",
        "CFBundleTypeRole": "Viewer",
        "LSHandlerRank": "Alternate",
        "LSItemContentTypes": [
            "public.zip-archive", "org.7-zip.7-zip-archive", "com.microsoft.windows-executable",
            "org.vcdiff.patch", "public.opentype-font", "public.truetype-collection-font",
            "public.truetype-ttf-font",
        ],
    })


def install_native(app):
    """Keep guest stdout and command lines out of persistent tool logs."""
    for bridge, selectors in [('WineServerBridge.m', ('logPath',)),
                              ('WineProcessBridge.m', ('logPath', 'logPath2'))]:
        file = app / bridge
        text = file.read_text()
        for variable in selectors:
            prefix = f'NSString *{variable} = '
            original = prefix + '[docs stringByAppendingPathComponent:@"bcd-log.txt"];'
            if text.count(original) != 1:
                raise ValueError(f'Unexpected Wine log destination in {bridge}')
            text = text.replace(original, prefix + 'getenv("IDECK_FILE_TOOL_SESSION") ? @"/dev/null" : '
                                + original[len(prefix):])
        file.write_text(text)


def _integrate_library_batch(replace):
    # Zero means there was nothing new. A failed library save sets the existing
    # error and passes nil to both callers, including the picker behind a sheet.
    anchor = '    func save(_ entry: LibraryEntry) {'
    replace('Library', anchor, '''    @MainActor
    func saveScannedGames(_ found: [LibraryEntry]) -> Int? {
        guard !found.isEmpty else { return 0 }
        var known = Set(entries.map { $0.relativePath.lowercased() })
        let additions = found.filter { known.insert($0.relativePath.lowercased()).inserted }
        guard !additions.isEmpty else { return 0 }
        guard !readOnly else {
            error = "GLaDiOS could not read the library file. Keep a copy or fix it before you change anything."
            return nil
        }
        var next = entries
        next.reserveCapacity(entries.count + additions.count)
        for var entry in additions {
            GameRecommendations.prepare(&entry, new: true)
            next.append(entry)
        }
        return persist(next) ? additions.count : nil
    }

''' + anchor)
    replace('LibraryBCD', 'static func run(done: @escaping (Int) -> Void)',
            'static func run(done: @escaping (Int?) -> Void)')
    replace('LibraryBCD', '''            DispatchQueue.main.async {
                let model = LibraryModel.shared
                let known = Set(model.entries.map { $0.relativePath.lowercased() })
                var added = 0
                for entry in found where !known.contains(entry.relativePath.lowercased()) {
                    model.save(entry)
                    added += 1
                }''', '''            DispatchQueue.main.async { [found] in
                guard let added = LibraryModel.shared.saveScannedGames(found) else { done(nil); return }''')
    replace('BCDAddGame', 'func addEveryGame() async -> Int', 'func addEveryGame() async throws -> Int')
    replace('BCDAddGameLive', '''    func addEveryGame() async -> Int {
        await withCheckedContinuation { done in
            BCDLibraryImport.run { added in done.resume(returning: added) }''',
            '''    func addEveryGame() async throws -> Int {
        try await withCheckedThrowingContinuation { done in
            BCDLibraryImport.run { added in
                if let added { done.resume(returning: added) }
                else {
                    let message = LibraryModel.shared.error ?? "GLaDiOS couldn't add the game to the library."
                    done.resume(throwing: BCDGameError(message))
                }
            }''')
    # Leaving the picker detaches its UI, not the library import. A later
    # picker can own the same focus layer when the old scan finishes.
    replace('BCDAddGame', '    @State private var busy = false',
            '''    @State private var batchID: UUID?
    private var busy: Bool { batchID != nil }''')
    replace('BCDAddGame', '        .onDisappear { focus.closeLayer(Self.layer) }',
            '''        .onDisappear {
            if busy { batchID = nil; everyGame = nil }
            focus.closeLayer(Self.layer)
        }''')
    replace('BCDAddGame', '        busy = true',
            '''        let id = UUID()
        batchID = id''')
    replace('BCDAddGame', '''            let count = await backend.addEveryGame()
            busy = false''', '''            let count: Int
            do { count = try await backend.addEveryGame() }
            catch {
                guard batchID == id else { return }
                batchID = nil
                everyGame = error.localizedDescription
                return
            }
            guard batchID == id else { return }
            batchID = nil''')
    # A successful scan can finish after the user opened a folder or a program.
    replace('BCDAddGame', '            load(folder)\n        }\n    }',
            '            if folder.isEmpty, picked == nil, problem == nil, focus.ownsLayer(Self.layer) { load(folder) }\n        }\n    }')
    replace('BCDSettingsLive', '            self?.addingGames = false',
            '''            self?.addingGames = false
            guard let added else { self?.addGamesMessage = LibraryModel.shared.error; return }''')


def integrate(replace):
    _integrate_library_batch(replace)
    # Reuse the existing bounded PE reader with an already validated fd.
    anchor = '        defer { try? h.close() }\n        func read(_ offset: UInt64, _ count: Int) -> Data {'
    replace('BCDGraphicsScan', anchor, '''        defer { try? h.close() }
        return inspect(h)
    }

    static func inspect(_ h: FileHandle) -> PEInfo? {
        func read(_ offset: UInt64, _ count: Int) -> Data {''')
    replace('BCDOpenGL', '[("", "Off"), (desktop, "桌面版 OpenGL"), (es, "OpenGL ES")]',
            '[("", "自动"), ("off", "关闭"), (desktop, "桌面版 OpenGL"), (es, "OpenGL ES")]')
    replace('BCDOpenGL', '默认为关闭。可以手动选择，也可由推荐配置或自动调优为本游戏启用。',
            '自动模式只为可识别的桌面 OpenGL 程序启用，手动选择优先。')
    replace('BCDOpenGL', '此功能默认关闭，推荐配置或自动调优也可以为个别游戏开启。',
            '默认自动识别，也可以单独关闭。')
    replace('MadeiraApp', '.onOpenURL { url in if !DeckJITNetwork.shared.handle(url),',
            '''.onOpenURL { url in
                    if url.isFileURL { DeckFileInbox.shared.receive(url); return }
                    if !DeckJITNetwork.shared.handle(url),''')
    anchor = '    func enableJIT() { settled { [weak self] in self?.requestJIT?() } }'
    replace('BCDLiveStore', anchor, anchor + '''

    func startFileTool(_ request: DeckToolRun) {
        guard !starting, LibraryModel.shared.current == nil else {
            LibraryModel.shared.error = DeckFileError.busy.localizedDescription
            return
        }
        starting = true
        settled { [weak self] in
            guard let self else { return }
            self.starting = false
            self.playing = (request.id, request.gameID)
            DeckGameFiles.launches.send(request)
        }
    }''')
    anchor = '            .onReceive(ShortcutRouter.shared.$pendingExe)'
    replace('ContentView', anchor, '''            .onReceive(DeckGameFiles.launches) { request in
                guard !Self.wineSequenceStarted, LibraryModel.sessionsThisRun == 0, !StikJITHelper.poolTaken else {
                    library.restartNotice = LibraryModel.restartMessage
                    return
                }
                guard library.current == nil, library.startingJIT == nil, launchAfterJIT == nil,
                      !DeckJITNetwork.shared.busy, !DeckMacPlayer.busy, !DeckPartnerInstaller.shared.busy,
                      wine_process_is_running() == 0, wineserver_is_running() == 0 else {
                    library.error = DeckFileError.busy.localizedDescription
                    return
                }
                guard jitReadyForLaunch(entry: request.id, then: { startTemporaryProgram(request) }) else { return }
                startTemporaryProgram(request)
            }
''' + anchor)
    anchor = '    private func startPreparedLibraryEntry(_ prepared: LibraryEntry) {'
    replace('ContentView', anchor, '''    private func startTemporaryProgram(_ request: DeckToolRun) {
        do {
            let entry = try DeckGameFiles.start(request)
            runWineFullSequence(profile: entry)
        } catch {
            DeckJITNetwork.shared.finish(reason:"tool.preflight.failed")
            library.error = DeckFileError.text(error)
        }
    }

''' + anchor)
    replace('ContentView', 'static func apply(_ entry: LibraryEntry) -> String? {\n        let shell = applyShell(entry)',
            'static func apply(_ entry: LibraryEntry, temporary: Bool = false) -> String? {\n        let shell = applyShell(entry)')
    replace('ContentView', 'if entry.desktop == true || (entry.runsInDesktop && entry.bits == 32) || servicesBatch32 {',
            'if temporary || entry.desktop == true || (entry.runsInDesktop && entry.bits == 32) || servicesBatch32 {')
    replace('ContentView', 'let windowsDesktopEntry = profile?.desktop == true',
            '''let toolProgram = LibraryModel.shared.deckTool?.program
        let toolFolder = LibraryModel.shared.deckTool?.gameDirectory
        let windowsDesktopEntry = toolFolder != nil || profile?.desktop == true''')
    replace('ContentView', 'profile.applyEnvironment(dockGame: keepInstallScript ? nil : dockGame)',
            '''profile.applyEnvironment(dockGame: keepInstallScript ? nil : dockGame, temporary: toolFolder != nil)
                if let toolFolder { setenv("BCD_GAME_FOLDER", toolFolder, 1) }''')
    replace('ContentView', 'dockTuned: Set<String> = [], dockEA: Bool = false) {',
            '''dockTuned: Set<String> = [], dockEA: Bool = false,
                                     windowsDock: DeckWindowsSession.DockTarget? = nil) {''')
    anchor = 'dockEA: DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption)'
    replace('ContentView', anchor + ')', anchor + ''',
                                windowsDock: .init(game, selected: options?.first { $0.index == launchOption }))''')
    anchor = '            // A Dock session publishes no fixed Steam game identity to its guests'
    replace('ContentView', anchor, '''            DeckWindowsSession.apply(profile, tool: toolProgram, dock: windowsDock,
                                     installing: keepInstallScript && dockGame == nil)
''' + anchor)
    replace('Library', 'func applyEnvironment(dockGame: Int? = nil)',
            'func applyEnvironment(dockGame: Int? = nil, temporary: Bool = false)')
    replace('Library', '            watchNoInputHint()',
            '            if deckTool == nil { watchNoInputHint() }')
    replace('Library', '        BCDGameSetup.prepare(self)', '        if !temporary { BCDGameSetup.prepare(self) }')
    replace('Library', '    @Published var current: UUID?', '''    var deckTool: DeckToolStage?
    @Published var current: UUID?''')
    replace('Library', 'if AutoTune.enabled { AutoTune.sessionBegan(entry,',
            'if deckTool == nil && AutoTune.enabled { AutoTune.sessionBegan(entry,')
    replace('Library', '            watchProgramEnd()', '''            if let stage = deckTool {
                pollTool(stage)
                if stage.last == nil { watchProgramEnd() }
            } else { watchProgramEnd() }''')
    replace('Library', '        } else if sawProcess && wineserver_is_running() == 0 { finish() }',
            '''        } else if wineserver_is_running() == 0 {
            if deckTool?.result() != nil { sawProcess = true }
            if sawProcess { finish() }
        }''')
    replace('Library', 'if AutoTune.enabled { autoTuneSessionEnded() }',
            'if deckTool == nil && AutoTune.enabled { autoTuneSessionEnded() }')
    replace('Library', '''        GameSaveAuto.sessionEnded(activeEntry, started: launchStarted)
        var report = sawProcess ? exitReport() : nil''',
            '''        if deckTool == nil { GameSaveAuto.sessionEnded(activeEntry, started: launchStarted) }
        var report = sawProcess ? (deckTool?.summary(quit: quitRequested) ?? exitReport()) : nil''')
    replace('Library', 'if sawProcess, SteamStartHint.applies(',
            'if deckTool == nil, sawProcess, SteamStartHint.applies(')
    replace('Library', '    func saveCurrentProfile() {', '''    func saveCurrentProfile() {
        guard deckTool == nil else { return }''')
    replace('Library', '        deckEALogin = nil\n        current = nil;',
            '        deckEALogin = nil\n        if deckTool != nil { unsetenv("IDECK_FILE_TOOL_SESSION") }\n'
            '        DeckFEXOptions.restoreEnvironment()\n        deckTool = nil\n        current = nil;')
    replace('Library', '        winios_post_key(0x12, 1); winios_post_key(0x73, 1)',
            '''        if deckTool?.requestClose() == true {
            sessionMessage = "已请求关闭程序，请在安装窗口中确认。"
            menu = false
            return
        }
        winios_post_key(0x12, 1); winios_post_key(0x73, 1)''')
    replace('Library', 'sessionMessage = "The game was asked to close. Confirm in the game if it asks."',
            '''sessionMessage = deckTool != nil ? "已请求关闭程序，请在安装窗口中确认。" :
                "The game was asked to close. Confirm in the game if it asks."''')
    title = 'title: BCDDuoFeatures.active && model.activeEntry?.desktop == true ? "Close Windows" : "Quit game"'
    for prefix in ['BCDMenuRow(id: "quit", ', 'answers: [.init(id: "quit", ']:
        replace('BCDSessionLive', prefix + title, prefix + 'title: model.deckTool != nil ? "结束临时程序" : ' + title[7:])
    replace('BCDSessionLive', 'confirm: BCDConfirm(title: "Quit the game?",',
            'confirm: BCDConfirm(title: model.deckTool != nil ? "结束临时程序？" : "Quit the game?",')
    replace('BCDSessionLive', 'message: BCDDuoFeatures.active && model.activeEntry?.desktop == true ? "Close all Windows',
            '''message: model.deckTool != nil ? "请先保存更改并等待安装完成。中断安装可能导致文件损坏。" :
                                               BCDDuoFeatures.active && model.activeEntry?.desktop == true ? "Close all Windows''')
    replace('Library', 'sessionMessage = SessionForceEnd.offerWords',
            'sessionMessage = deckTool != nil ? "程序仍在运行。可在菜单中选择「立即结束临时程序」。" : SessionForceEnd.offerWords')
    for field, text in [
        ('menuTitle', '立即结束临时程序'), ('menuDetail', '未完成的安装可能损坏文件。'),
        ('confirmTitle', '立即结束临时程序？'), ('confirmMessage', '将中断程序和子进程，正在写入的文件可能损坏。'),
        ('answerTitle', '立即结束临时程序'), ('endingWords', '正在结束临时程序…'),
        ('stuckWords', '未能结束临时程序，请重新打开 GLaDiOS。'),
    ]:
        key = 'SessionForceEnd.' + field
        replace('BCDSessionLive', key, f'model.deckTool != nil ? "{text}" : {key}')
