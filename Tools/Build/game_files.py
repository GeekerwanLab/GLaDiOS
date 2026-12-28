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
    # Only stage recovery when the current rule could change the entry itself.
    anchor = '    private static var marks: [String: String] {'
    replace('GameRecommendationsApply', anchor, '''    static func projectedEntry(_ entry: LibraryEntry) -> LibraryEntry {
        guard let rec = recommendation(for: entry) else { return entry }
        var projected = entry
        takeEntryFields(rec, &projected)
        return projected
    }

    enum ScanRecovery { case applied, manual, retry }

    static func recoverScan(_ entry: inout LibraryEntry) -> ScanRecovery {
        let path = entry.windowsPath, key = path.lowercased()
        let mark = marks[key]
        if mark == "" { return .manual }
        // Check the same hash as followsList, but distinguish a read failure from a player's edit.
        guard entry.desktop != true, let url = GameProfile(windowsPath: path).url else { return .retry }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            if let mark, !mark.hasSuffix("#" + fileHash(text)) { return .manual }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && mark == nil {
            // First sight may still need to create the profile.
        } catch { return .retry }
        // An older mark for the same rule ID cannot confirm a new version or file.
        if let mark {
            guard let rec = recommendation(for: entry) else { return .retry }
            if mark == stamp(rec) {
                takeEntryFields(rec, &entry)
                return .applied
            }
        }
        guard let found = due(path, steamAppID: entry.steamAppID, ownLines: entry.config, title: entry.title) else {
            return marks[key] == "" ? .manual : .retry
        }
        guard put(found.rec, to: path, found.kind, title: entry.title), marks[key] == stamp(found.rec) else {
            return .retry
        }
        takeEntryFields(found.rec, &entry)
        return .applied
    }

''' + anchor)
    # A failed first profile write can leave a saved entry editable before the rule takes effect.
    replace('GameRecommendationsApply', '''),
           put(found.rec, to: entry.windowsPath, found.kind, title: entry.title), found.kind == .firstSight {
            takeEntryFields(found.rec, &entry)''', ''') {
            var fields = found.rec
            if !new, found.kind == .firstSight, marks[entry.windowsPath.lowercased()] == nil {
                if entry.fastSync != nil { fields.fastSync = nil }
                if entry.semaphoreFastPath != nil { fields.semaphoreFastPath = nil }
                if entry.fpsMode != 1 { fields.fpsMode = nil }
                if entry.iDeckAutomaticResolution != entry.resolution { fields.resolution = nil }
                if entry.display != nil { fields.display = nil }
            }
            guard put(found.rec, to: entry.windowsPath, found.kind, title: entry.title),
                  found.kind == .firstSight || (new && marks[entry.windowsPath.lowercased()] == stamp(found.rec)) else { return false }
            takeEntryFields(fields, &entry)''')
    # A matching stamp still needs the original bytes. Defer the read in due until a rule changes.
    replace('GameRecommendationsApply', 'let text = GameProfile(windowsPath: windowsPath).text',
            'var text: String { GameProfile(windowsPath: windowsPath).text }')
    replace('GameRecommendationsApply', 'mark.hasPrefix(rec.id + "#") else { return false }',
            '''mark == stamp(rec),
              GameProfile(windowsPath: entry.windowsPath).text.utf8.elementsEqual(rec.fileText.utf8) else { return false }''')
    replace('GameRecommendationsApply', 'guard file.text == rec.fileText else {',
            'guard file.text.utf8.elementsEqual(rec.fileText.utf8) else {')
    # The first write records which new games may still need their entry fields.
    replace('Library', '    private struct Document: Codable { var version: Int; var entries: [LibraryEntry] }',
            '    private struct Document: Codable { var version: Int; var entries: [LibraryEntry]; var pendingScanIDs: [UUID]? }')
    anchor = '    func remove(_ id: UUID) {'
    replace('Library', anchor, '''
    private var pendingScanIDs = Set<UUID>()

    private func sameScanFields(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
        // Assigning even the same resolution can disable automatic panel matching.
        a.fastSync == b.fastSync && a.semaphoreFastPath == b.semaphoreFastPath
            && a.fpsMode == b.fpsMode && a.display == b.display
            && a.resolution == b.resolution && a.iDeckAutomaticResolution == b.iDeckAutomaticResolution
    }

''' + anchor)
    replace('Library', '                entries = doc.entries',
            '                pendingScanIDs = Set(doc.pendingScanIDs ?? [])\n                entries = doc.entries')
    replace('Library', '    private func persist(_ next: [LibraryEntry]) -> Bool {',
            '''    private func persist(_ next: [LibraryEntry], newScanIDs: [UUID]? = nil, retryScanIDs: [UUID]? = nil) -> Bool {''')
    replace('Library', '            try encoder.encode(Document(version: 1, entries: next)).write(to: file, options: .atomic)',
            '''            var pending = retryScanIDs ?? []
            if !pendingScanIDs.isEmpty && retryScanIDs == nil {
                // A prior batch's second write failed. Keep only unchanged surviving rows.
                var prior: [UUID: LibraryEntry] = [:]
                for row in entries where pendingScanIDs.contains(row.id) { prior[row.id] = row }
                for row in next {
                    guard let old = prior[row.id], old.relativePath == row.relativePath,
                          old.config == row.config, sameScanFields(old, row) else { continue }
                    pending.append(row.id)
                }
            }
            if let newScanIDs { pending.append(contentsOf: newScanIDs) }
            let document = Document(version: 1, entries: next, pendingScanIDs: pending.isEmpty ? nil : pending)
            try encoder.encode(document).write(to: file, options: .atomic)
            // Even an empty first-stage list defers publication until preparation finishes.
            if newScanIDs != nil { return true }
            pendingScanIDs = Set(pending)''')
    replace('Library', '        for i in next.indices {\n            if GameRecommendations.prepare(&next[i]) { changed = true }',
            '''        var retry: [UUID] = []
        for i in next.indices {
            if pendingScanIDs.contains(next[i].id) {
                switch GameRecommendations.recoverScan(&next[i]) {
                case .applied: changed = true
                case .manual: break
                case .retry: retry.append(next[i].id)
                }
            } else if GameRecommendations.prepare(&next[i]) { changed = true }''')
    replace('Library', '        if changed { persist(next) }',
            '''        if pendingScanIDs.isEmpty {
            if changed { persist(next) }
        } else if changed {
            persist(next, retryScanIDs: retry)
        } else {
            pendingScanIDs = Set(retry)
        }''')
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
        let prior = entries
        var next = prior + additions
        var newScanIDs: [UUID] = []
        for row in additions where !sameScanFields(row, GameRecommendations.projectedEntry(row)) {
            newScanIDs.append(row.id)
        }
        guard persist(next, newScanIDs: newScanIDs) else { return nil }
        var changed = Set<UUID>()
        for i in prior.count..<next.count {
            let original = next[i]
            if GameRecommendations.prepare(&next[i], new: true), !sameScanFields(original, next[i]) {
                changed.insert(original.id)
            }
        }
        if changed.isEmpty {
            entries = next
        } else if !persist(next) {
            // The games are registered. Publish the first write and retain the failed field changes.
            pendingScanIDs.formUnion(changed)
            entries = prior + additions
        }
        return additions.count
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
    # Confirm each legacy setting in its destination before dropping it from the entry.
    replace('BCDGamePageLive', r'''        if entry.avx == true { LibraryPrefs.setAVX(true, for: path); moved.append("avx") }
        if entry.reportNVIDIA == true { LibraryPrefs.setNvidia(true, for: path); moved.append("nvidia") }
        if #available(iOS 26.0, *) {
            if entry.frameGeneration == true, file.get("env.MADEIRA_FRAMEGEN") == nil {
                file.set("env.MADEIRA_FRAMEGEN", "1"); moved.append("framegen")
            }
        }
        if let factor = entry.metalFXUpscale, file.get("metalfx-upscale") == nil {
            file.set("metalfx-upscale", factor == factor.rounded() ? String(Int(factor)) : String(factor))
            moved.append("metalfx")
        }
        if let config = entry.config, !config.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // The entry's lines first, the file's after: a key both set keeps the file's value.
            let old = file.text
            file.text = config + (config.hasSuffix("\n") ? "" : "\n") + old
            moved.append("config")
        }
        guard !moved.isEmpty else { return false }
        entry.avx = nil
        entry.reportNVIDIA = nil
        if moved.contains("framegen") { entry.frameGeneration = nil }
        entry.metalFXUpscale = nil
        entry.config = nil''', r'''        if entry.avx == true {
            LibraryPrefs.setAVX(true, for: path)
            if LibraryPrefs.avx(path) { entry.avx = nil; moved.append("avx") }
        }
        if entry.reportNVIDIA == true {
            LibraryPrefs.setNvidia(true, for: path)
            if LibraryPrefs.nvidia(path) { entry.reportNVIDIA = nil; moved.append("nvidia") }
        }
        // The usual text getter treats every read error as an empty profile.
        func readProfile() -> String? {
            guard let url = file.url else { return nil }
            do { return String(data: try Data(contentsOf: url), encoding: .utf8) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { return "" }
            catch { return nil }
        }
        var frame = false
        if #available(iOS 26.0, *) { frame = entry.frameGeneration == true }
        let switches = frame || entry.metalFXUpscale != nil
        let config: String? = entry.config.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if switches || config != nil, let old = readProfile() {
            var text = old
            var pending: [String] = []
            let values = switches ? GameProfile.parse(old) : [:]
            func copySwitch(_ key: String, _ value: String, _ name: String) {
                if let current = values[key], !current.isEmpty {
                    if current == value { moved.append(name) }
                    return
                }
                if text.isEmpty { text = "# BCD settings for \(path)\n# bcd.cfg syntax; keys here win over bcd.cfg.\n" }
                if text.utf8.last != 0x0A { text += "\n" }
                text += "\(key) = \(value)\n"
                pending.append(name)
            }
            if frame { copySwitch("env.MADEIRA_FRAMEGEN", "1", "framegen") }
            if let factor = entry.metalFXUpscale {
                copySwitch("metalfx-upscale", factor == factor.rounded() ? String(Int(factor)) : String(factor), "metalfx")
            }
            if let config {
                // The profile may have been written before a failed library save.
                let prefix = config.utf8.last == 0x0A ? config : config + "\n"
                if old.utf8.starts(with: prefix.utf8) || old.utf8.elementsEqual(config.utf8) {
                    moved.append("config")
                } else {
                    text = prefix + text  // Existing settings still win.
                    pending.append("config")
                }
            }
            if !pending.isEmpty {
                if !text.hasSuffix("\n") { text += "\n" }
                file.text = text
                if let stored = readProfile(), stored.utf8.elementsEqual(text.utf8) { moved += pending }
            }
        }
        guard !moved.isEmpty else { return false }
        if moved.contains("framegen") { entry.frameGeneration = nil }
        if moved.contains("metalfx") { entry.metalFXUpscale = nil }
        if moved.contains("config") { entry.config = nil }''')


def integrate_config_edits(read, replace):
    # A successful full-file edit supersedes a pending migration, including keys
    # the user removed. Do not run automatic recommendations on that same edit.
    anchor = """    func remove(_ id: UUID) {
        persist(entries.filter { $0.id != id })
    }"""
    replace("Library", anchor, anchor + r"""

    func saveEditedConfig(_ entry: LibraryEntry, verifying text: String? = nil, onlyUpscale: Bool = false) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            save(entry)
            return entries.contains { $0.id == entry.id }
        }
        var row = entries[index]
        guard row.config != nil || row.frameGeneration == true || row.metalFXUpscale != nil else { return true }
        if let text {
            guard let url = GameProfile(windowsPath: row.windowsPath).url else { return false }
            let stored: Data?
            do { stored = try Data(contentsOf: url) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { stored = nil }
            catch { return false }
            let clear = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let expected: Data? = clear ? nil : Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
            guard stored == expected || (!clear && stored == Data(text.utf8)) else { return false }
        }
        if onlyUpscale {
            // A failed migration can also leave this switch in the old inline text.
            if let config = row.config, !config.isEmpty {
                let lines = config.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
                var kept = ""
                for line in lines where GameProfile.parse(String(line))["metalfx-upscale"] == nil {
                    let end = line.endIndex == config.endIndex ? line.endIndex : config.index(after: line.endIndex)
                    kept += config[line.startIndex..<end]
                }
                row.config = kept.isEmpty ? nil : kept
            }
        } else {
            row.config = nil
            if row.frameGeneration == true { row.frameGeneration = nil }
        }
        row.metalFXUpscale = nil
        var next = entries
        next[index] = row
        return persist(next)
    }""")
    page = "BCDGamePageLive"
    anchor = '        if (file.get(key) ?? "") != value { file.set(key, value.isEmpty ? nil : value) }'
    replace(page, anchor, """        // An explicit Off also supersedes an old scale that has not reached the file.
        if key == "metalfx-upscale",
           entry.metalFXUpscale != nil || entry.config.flatMap({ GameProfile.parse($0)[key] }) != nil,
           LibraryModel.shared.entries.contains(where: { $0.id == entry.id }) {
            guard let url = file.url else { return }
            func storedScale() -> String? {
                do { return GameProfile.parse(try String(contentsOf: url, encoding: .utf8))[key] ?? "" }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { return "" }
                catch { return nil }
            }
            guard let current = storedScale() else { return }
            if current != value {
                file.set(key, value.isEmpty ? nil : value)
                guard storedScale() == value else { return }
            }
            _ = LibraryModel.shared.saveEditedConfig(entry, onlyUpscale: true)
            return
        }
""" + anchor)
    last = "        if !LibraryModel.shared.entries.contains(where: { $0.id == entry.id }) { LibraryModel.shared.save(entry) }"
    end = "\n    }\n\n    func knownStoreGames("
    if "    func saveConfigChecked(" in read(page):
        # The checked editor already verified the file, including deletion.
        replace(page, last + end,
                "        guard LibraryModel.shared.saveEditedConfig(entry) else { throw CocoaError(.fileWriteUnknown) }" + end)
    else:
        replace(page, "        if profile.text != text { profile.text = text }\n" + last + end,
                """        if !profile.text.utf8.elementsEqual(text.utf8) { profile.text = text }
        _ = LibraryModel.shared.saveEditedConfig(entry, verifying: text)""" + end)

    policy = "GameRecommendationsApply"
    source = read(policy)
    if "static func reset(_ entry: inout LibraryEntry, to rec:" not in source:
        # The original reset clears entry.config before attempting the file.
        # Move that cleanup (and any other pending choices) after confirmation.
        start = source.index("        entry.config = nil\n")
        guard = source.index("        guard let rec = recommendation(for: entry) else { clear(", start)
        stop = source.index("\n    }", guard)
        replace(policy, source[start:stop], """        let rec = recommendation(for: entry)
        if let rec {
            guard put(rec, to: entry.windowsPath, .reset, title: entry.title) else { return nil }
        } else {
            clear(entry.windowsPath, title: entry.title)
            guard let url = GameProfile(windowsPath: entry.windowsPath).url else { return nil }
            do { _ = try Data(contentsOf: url); return nil }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            catch { return nil }
        }
""" + source[start:guard] + """        if let rec { takeEntryFields(rec, &entry) }
        return rec""")
        replace(policy, "        put(rec, to: windowsPath, .reset, title: title)",
                "        guard put(rec, to: windowsPath, .reset, title: title) else { return nil }")
    for indent in ("        ", "            "):
        anchor = "\n" + indent + "entry.config = nil"
        replace(policy, anchor, anchor + "\n" + indent + "if entry.frameGeneration == true { entry.frameGeneration = nil }"
                + "\n" + indent + "entry.metalFXUpscale = nil")
