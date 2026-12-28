# SPDX-License-Identifier: GPL-3.0-only
"""Remove the retired storefront from the assembled host, retaining the ZIP reader used by mods."""

REMOVED = frozenset((
    'SwiftItch/ItchAPI.swift', 'SwiftItch/ItchInstall.swift', 'SwiftItch/ItchLibrary.swift',
    'SwiftItch/itch_7z.c', 'SwiftItch/itch_7z.h',
    'BCDItch/BCDItchViews.swift', 'BCDItch/BCDLiveStoreItch.swift',
))
ZIP = 'SwiftItch/ItchArchive.swift'
MOD_ZIP = 'BCDMods/DeckModArchive.swift'


def integrate(read, files, replace, section):
    def drop(unit, *starts):
        for start in starts:
            lines = [line for line in read(unit).splitlines(keepends=True) if line.lstrip().startswith(start)]
            if len(lines) != 1:
                raise ValueError(('Store adapter drift', unit, start))
            replace(unit, lines[0], '')

    store = 'BCDStore'
    replace(store, 'case steam, epic, gog, itch, ea, amazon, local', 'case steam, epic, gog, ea, amazon, local')
    drop(store, 'case .itch:')
    section(store, "    /// A store's own tool", '// MARK: - The store', '}\n\n')
    section('BCDLiveFrontEnd', '        case .itchKey:', '        case .addGame, .details:', '')
    unit = 'BCDLibraryView'
    call = '                    BCDLibraryItchTool(filter: filter, query: query)\n'
    if read(unit).count(call) != 2:
        raise ValueError('Expected both library layouts')
    files[unit] = read(unit).replace(call, '')
    section(unit, '/// Shared store controls so the native Duo library', '/// A wide library shows', '')
    cards = 'BCDStores/BCDStoreCards'
    drop(cards, 'BCDItchCard()')
    replace(cards, 'The itch.io and EA cards', 'The store cards')
    for unit in ('BCDAccounts', cards):
        replace(unit, "(itch.io, the experimental EA store)", "(EA and Amazon Games)")

    replace('BCDAccountsLive', "itch.io's and the EA store's cards", 'EA and Amazon account cards')
    replace('BCDAccountsLive', "itch.io's and the experimental EA store's cards", 'EA and Amazon account cards')
    ea = 'BCDEA/BCDLiveStoreEA'
    replace(ea, "after itch.io's merge", "after Epic's merge")
    replace(ea, "downloads, after itch.io's.", "downloads, after Epic's.")
    replace(ea, "after itch.io's: an EA game", "after Epic's: an EA game")

    # A failed library write must leave the previous store link and Epic's argument baseline intact.
    epic = 'BCDEpic/BCDEpicDriver'
    replace(epic, '''        if entry.arguments.isEmpty || entry.arguments == record.arguments {
            entry.arguments = launch.arguments
            record.arguments = launch.arguments
        }''', '''        let useDefaultArguments = entry.arguments.isEmpty || entry.arguments == record.arguments
        if useDefaultArguments { entry.arguments = launch.arguments }''')
    link = '        record.entryID = entry.id'
    checked = '        guard LibraryModel.shared.entries.contains(where: { $0.id == entry.id }) else { return }\n' + link
    replace('BCDGOG/BCDGOG', link, checked)
    replace(epic, link, checked + '\n        if useDefaultArguments { record.arguments = launch.arguments }')
    replace(epic, '''                LibraryModel.shared.save(changed)
                record.arguments = launch.arguments''', '''                LibraryModel.shared.save(changed)
                if LibraryModel.shared.entries.contains(where: { $0.id == changed.id && $0.arguments == changed.arguments }) {
                    record.arguments = launch.arguments
                }''')

    live = 'BCDLiveStore'
    drop(live, 'itchChanges,', 'itchAppeared()', 'itchBecameActive()', 'itchMerge(', 'if let entry = itchPlayEntry(',
         'if itchAccountAction(signIn: true', 'if itchAccountAction(signIn: false', 'itchRefresh()',
         'case .itchKey:', 'case .itchFind:')
    for action in ('install', 'update', 'uninstall', 'pause', 'resume', 'cancel'):
        drop(live, 'if itch(.'+action+',')
    replace(live, ' + itchAccounts()', '')
    replace(live, ' + itchDownloads()', '')
    replace(live, "   // itch.io's, the EA store's and Amazon's downloads (BCDItch/, BCDEA/, BCDAmazon/)", '')
    replace(live, '   // itch.io has no file check (the archive is checked as it is unpacked)', '')
    section(live, "    /// A store's own tool", '    func refreshLibrary()', '')
    section(live, "    /// itch.io's API key", '    var id: String', '\n')
    page = 'BCDGamePageLive'
    drop(page, '// An installed itch.io', 'BCDLiveStore.shared.itchOpened(',
         'BCDLiveStore.shared.itchDetailChanges,', '// An itch.io or EA', '// The same for an itch.io or EA',
         "// current build (Check files); GOG's Repair")
    replace(page, 'BCDLiveStore.shared.itchEntryID(game.id) ?? ', '')
    replace(page, 'BCDLiveStore.shared.itchNote(game.id) ?? ', '')
    replace(page, '/// itch.io or EA game keeps', '/// EA game keeps')
    files[page] = read(page).replace('game.store == .itch || ', '')
    section(page, '        // The same for an itch.io game', '        // A Steam game before its install', '''        let ea = BCDLiveStore.shared.eaInstallAdvice(game.id)
        if d.installBlocker == nil { d.installBlocker = ea.blocker }
        if d.installWarning == nil { d.installWarning = ea.warning }
''')
    replace('BCDCompatibilityCore', 'case "steam", "gog", "itch":', 'case "steam", "gog":')
    # Keep the old directory protected in BCDDriveFolderCleaner. Local library
    # entries and files remain in place and no migration opens store credentials.
    drop('ConfigCatalog.generated', 'ConfigOption(key: "env.BCD_ITCH"')
    replace('BCDSettingsAll', '!backend.catalogKeys.contains(key) &&',
            'key != "env.BCD_ITCH" && !backend.catalogKeys.contains(key) &&')
    replace('ConfigCatalog.generated', 'Minutes a Steam, Epic, GOG, EA or itch.io download',
            'Minutes a Steam, Epic, GOG, EA or Amazon download')
    section('BCDSettingsSections', 'note: "A Steam, Epic, GOG, EA or itch.io download', '                                    choices: BCDBackgroundRows',
            '''note: "离开 GLaDiOS 后继续下载的时间。iOS 26 及更高版本也可以通过系统后台任务继续下载。",
''')

    # The two mod installers only consume entries() and unpack() for ZIPs.
    # Retain the upstream license, path checks, staging and CRC verification.
    archive = ZIP[:-6]
    section(archive, '// Unpacking an itch.io download', 'enum ItchArchiveError',
            '// Local ZIP and ZIP64 imports for mods and aspect-ratio fixes.\n')
    zip_source, marker, _ = read(archive).partition('// MARK: .7z (itch_7z.c)')
    if not marker or not zip_source.rstrip().endswith('}'):
        raise ValueError('Upstream ZIP split changed')
    files[archive] = zip_source.rstrip() + '\n'
    for name in (archive, 'BCDMods/BCDModImport', 'BCDMods/BCDAspectRatioInstaller'):
        files[name] = read(name).replace('ItchArchive', 'DeckModArchive')

    # Only update or repair has previous defaults to compare with the user's current choices.
    gog = 'BCDGOG/BCDGOG'
    # Stop removes the queue job before a detached update has finished publishing its entry.
    requested = '    private var requested: [String: BCDGOGJobKind] = [:]'
    replace(gog, requested, requested + '''
    private var finishingUpdates = Set<String>()

    // The library may have moved ahead of the installation receipt, or vice versa.
    private func entryBaseline(_ record: BCDGOGInstallRecord, _ entry: LibraryEntry) -> BCDGOGPlayTask? {
        guard record.entryID == entry.id, let saved = entry.gogDefaults,
              saved.productID == record.productID, saved.previousBuildID == record.entryBuildID else {
            return record.pendingEntryPlay ?? record.play
        }
        return .init(path: saved.path, arguments: saved.arguments,
                     workingDirectory: saved.workingDirectory, category: saved.category)
    }

    // A recovered entry is usable if applying the same per-field merge would leave it unchanged.
    private func entryIsCurrent(_ entry: LibraryEntry, for record: BCDGOGInstallRecord) -> Bool {
        guard let task = record.play, let old = entryBaseline(record, entry),
              let folder = record.hostFolder else { return false }
        let before = BCDGOGInstall.launch(record, play: old, program: old.path, working: old.workingDirectory)
        let now = BCDGOGInstall.launch(record, play: task, program: task.path, working: task.workingDirectory)
        return entry.relativePath == now.relativePath &&
            (entry.arguments != before.arguments || entry.arguments == now.arguments) &&
            (entry.workingDirectory != before.workingDirectory || entry.workingDirectory == now.workingDirectory) &&
            (entry.launchMode != before.launchMode || entry.launchMode == now.launchMode) &&
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(task.path).path)
    }''')
    replace(gog, '        if let job = queue.job(key(id)), job.state == .active, job.progress.phase == .finishing {',
            '''        let job = queue.job(key(id))
        if finishingUpdates.contains(id) || (job?.state == .active && job?.progress.phase == .finishing) {''')
    # If the library write fails, the installed files advance but the entry's defaults don't.
    play = '    var play: BCDGOGPlayTask?'
    replace('BCDGOG/BCDGOGInstall', play, play + '''
    var pendingEntryPlay: BCDGOGPlayTask?
    var pendingEntryBuildID: String?
    var entryBuildID: String { pendingEntryPlay == nil ? buildID : (pendingEntryBuildID ?? buildID) }''')
    # If only the install record write fails, the library knows which defaults replaced that build.
    entry = 'struct LibraryEntry: Codable, Identifiable {'
    replace('Library', entry, entry + '''
    final class GOGDefaults: Codable, Sendable, Equatable {
        let productID, previousBuildID, path, arguments, workingDirectory, category: String
        init(productID: String, previousBuildID: String, path: String, arguments: String,
             workingDirectory: String, category: String) {
            self.productID = productID
            self.previousBuildID = previousBuildID
            self.path = path
            self.arguments = arguments
            self.workingDirectory = workingDirectory
            self.category = category
        }

        static func == (lhs: GOGDefaults, rhs: GOGDefaults) -> Bool {
            if lhs === rhs { return true }
            return lhs.productID.utf8.elementsEqual(rhs.productID.utf8) &&
                lhs.previousBuildID.utf8.elementsEqual(rhs.previousBuildID.utf8) &&
                lhs.path.utf8.elementsEqual(rhs.path.utf8) &&
                lhs.arguments.utf8.elementsEqual(rhs.arguments.utf8) &&
                lhs.workingDirectory.utf8.elementsEqual(rhs.workingDirectory.utf8) &&
                lhs.category.utf8.elementsEqual(rhs.category.utf8)
        }
    }
    var gogDefaults: GOGDefaults?''')
    update = '''            var record = try await Task.detached(priority: .utility) {
                try BCDGOGInstall.finishUpdate(plan, info: info, stage: stage, record: old).record
            }.value
'''
    replace(gog, update + '            makeEntry(&record)', '''            finishingUpdates.insert(id)
            defer { finishingUpdates.remove(id) }
''' + update + '''            var baseline = old
            var pending = old.entryID == nil ? nil : (old.pendingEntryPlay ?? old.play)
            var linkedID = old.entryID
            let task = record.play
            makeEntry(&record, prepare: { entry in
                baseline.play = entryBaseline(old, entry)
                if let task {
                    entry.gogDefaults = .init(productID: old.productID, previousBuildID: old.entryBuildID,
                                              path: task.path, arguments: task.arguments,
                                              workingDirectory: task.workingDirectory, category: task.category)
                }
                return baseline
            }) { target in
                guard let saved = LibraryModel.shared.entries.first(where: { $0.id == target.id }) else { return }
                linkedID = saved.id
                let applied = saved.relativePath == target.relativePath && saved.arguments == target.arguments &&
                              saved.workingDirectory == target.workingDirectory && saved.launchMode == target.launchMode
                pending = old.entryID == saved.id && !applied ? baseline.play : nil
            }
            record.entryID = linkedID
            record.pendingEntryPlay = pending
            record.pendingEntryBuildID = pending == nil ? nil : old.entryBuildID''')
    # A failed rebuild must not publish a temporary UUID or discard the pending defaults.
    replace(gog, '''        if record.entryID.flatMap({ id in LibraryModel.shared.entries.first { $0.id == id } }) == nil {
            makeEntry(&record)
            try? BCDGOGInstall.save(record, base: Self.folder)
            installs[id] = record
        }
        guard let entry = record.entryID.flatMap({ id in LibraryModel.shared.entries.first { $0.id == id } }) else {''',
            '''        var entry = record.entryID.flatMap { id in LibraryModel.shared.entries.first { $0.id == id } }
        if entry == nil || record.pendingEntryPlay != nil {
            if let current = entry {
                if !entryIsCurrent(current, for: record) { entry = nil }
            } else {
                makeEntry(&record)
                entry = record.entryID.flatMap { id in LibraryModel.shared.entries.first { $0.id == id } }
            }
            if entry != nil {
                record.pendingEntryPlay = nil
                record.pendingEntryBuildID = nil
                try? BCDGOGInstall.save(record, base: Self.folder)
                installs[id] = record
            }
        }
        guard let entry else {''')
    replace(gog, 'private func makeEntry(_ record: inout BCDGOGInstallRecord) {',
            '''private func makeEntry(_ record: inout BCDGOGInstallRecord,
                           prepare: (inout LibraryEntry) -> BCDGOGInstallRecord? = { _ in nil },
                           afterSave: (LibraryEntry) -> Void = { _ in }) {''')
    save = '        LibraryModel.shared.save(entry)'
    replace(gog, save, save + '\n        afterSave(entry)')
    replace(gog, '''        entry.arguments = launch.arguments
        entry.workingDirectory = launch.workingDirectory
        if entry.launchMode == nil { entry.launchMode = launch.launchMode }''',
            '''        if let previous = prepare(&entry), previous.entryID == entry.id, let old = previous.play {
            let defaults = BCDGOGInstall.launch(previous, play: old, program: old.path, working: old.workingDirectory)
            if entry.arguments == defaults.arguments { entry.arguments = launch.arguments }
            if entry.workingDirectory == defaults.workingDirectory { entry.workingDirectory = launch.workingDirectory }
            if entry.launchMode == defaults.launchMode { entry.launchMode = launch.launchMode }
        } else {
            entry.arguments = launch.arguments
            entry.workingDirectory = launch.workingDirectory
            if entry.launchMode == nil { entry.launchMode = launch.launchMode }
        }''')


def finish_staging(app):
    """Only called on restore's new, validated staging tree."""
    header = app/'Madeira-Bridging-Header.h'
    text = header.read_text()
    start = text.index('// itch.io downloads:')
    end = text.index('#import "SwiftItch/itch_7z.h"\n', start) + len('#import "SwiftItch/itch_7z.h"\n')
    header.write_text(text[:start] + text[end:])
    if (app/MOD_ZIP).exists() or 'enum DeckModArchive {' not in (app/ZIP).read_text():
        raise ValueError('Expected a single adapted ZIP reader')
    (app/ZIP).rename(app/MOD_ZIP)
    for path in REMOVED:
        (app/path).unlink()
    for folder in ('BCDItch', 'SwiftItch'):
        (app/folder).rmdir()


def prune_project(objects):
    """Update actual Xcode file references and build phases, including the C reader."""
    refs = {item.get('path'): key for key, item in objects.items() if item['isa'] == 'PBXFileReference'}
    objects[refs[ZIP]]['path'] = MOD_ZIP
    remove = {refs[path] for path in REMOVED}
    remove |= {key for key, item in objects.items() if item.get('fileRef') in remove}
    for key in remove:
        del objects[key]
    for item in objects.values():
        for field in ('children', 'files'):
            if field in item:
                item[field] = [key for key in item[field] if key not in remove]
