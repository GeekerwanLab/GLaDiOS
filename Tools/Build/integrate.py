#!/usr/bin/env python3
"""Apply the GLaDiOS frontend and model adapters to a clean local compatibility tree."""
import argparse
from pathlib import Path
root = Path(__file__).resolve().parents[2]
p = argparse.ArgumentParser()
p.add_argument('--base', type=Path, default=root.parent/'work/bcd/r17/native/app/Madeira')
p.add_argument('--to', type=Path, default=root.parent/'work/bcd/r18/native/app/Madeira')
options = p.parse_args()
origin, out = options.base.resolve(), options.to.resolve()
if origin == out:
    raise ValueError("The source snapshot and the destination must be distinct")
files = {}
def read(name):
    if name not in files: files[name]=(origin/(name+'.swift')).read_text()
    return files[name]
def replace(name, old, new):
    s=read(name)
    if s.count(old)!=1: raise ValueError((name,old[:55],s.count(old)))
    files[name]=s.replace(old,new)
def section(name, begin, end, new):
    s=read(name)
    i=s.index(begin)
    j=s.index(end,i+len(begin))
    files[name]=s[:i]+new+s[j:]
def emit():
    for name,s in files.items():
        target=out/(name+'.swift')
        target.parent.mkdir(exist_ok=True,parents=True)
        stamp='// Modified 2026-12-22 for GLaDiOS. Retain the original license and additional notices below.\n'
        # The shared input sources keep their SPDX, BCD and contributor
        # notices at byte zero, as checked by the upstream turbo suite.
        if name.startswith(('BCDTurbo', 'BCDInput')):
            header, gap, body = s.partition('\n\n')
            if not gap or not header.startswith('// SPDX-License-Identifier:') or '// BCD Material:' not in header:
                raise ValueError(f'Unexpected input source header in {name}')
            updated = header + '\n' + stamp.replace('below.', 'above.') + '\n' + body
        else:
            updated = stamp + s
        if target.exists() and target.read_text()==updated: continue
        target.write_text(updated)
        print('GLaDiOS',name)

# The native Duo split view keeps its own navigation stack. Other devices
# use a different view tree and do not compile the previous fixed shell.
section('BCDFrontEnd','/// Tabs across the top','enum BCDTab:', '''struct BCDFrontEnd: View {
    let store: BCDStore
    var tab: BCDTab = .home
    var focus: BCDFocus? = nil
    var body: some View {
        Group {
            if BCDDuoFeatures.active {
                BCDDuoFrontEnd(store: store, tab: tab, focus: focus)
            } else {
                DeckRoot(store: store, initial: tab, suppliedFocus: focus)
            }
        }
        .deckCollectionAlert(store.deck, from: .library)
    }
}

''')
replace('BCDStore','    @Published var games: [BCDGame] = []','''    let deck = DeckHub()
    private var storage: [BCDGame] = []
    var games: [BCDGame] {
        get { storage }
        set {
            objectWillChange.send()
            storage = newValue
            deck.load(storage, differences: savesDiffer)
        }
    }

    /// Keep the engine's status views up to date without copying the full
    /// array for each tick. Ignore stale offsets after a concurrent refresh.
    func applyTransferProgress(_ changes: [(index: Int, id: String, state: BCDGameState)]) {
        guard !inGame, !changes.isEmpty else { return }
        objectWillChange.send()
        var reclassify = false
        for c in changes where storage.indices.contains(c.index) {
            guard storage[c.index].id == c.id, storage[c.index].store == .steam else { continue }
            let old = storage[c.index].catalogAvailability
            storage[c.index].state = c.state
            if old != storage[c.index].catalogAvailability { reclassify = true }
            deck.progress(storage[c.index])
        }
        if reclassify { deck.load(storage, differences: savesDiffer) }
    }''')
replace('BCDStore','    @Published var savesDiffer: [String] = []','''    @Published var savesDiffer: [String] = [] {
        didSet { if oldValue != savesDiffer { deck.load(storage, differences: savesDiffer) } }
    }''')
replace('BCDStore','    @Published var inGame = false','''    @Published var inGame = false {
        didSet { deck.session(inGame, games: storage, differences: savesDiffer) }
    }''')
# An owned Steam title is not necessarily installed. Never walk its guessed
# install path during scene creation, or replace newer download progress with
# an array captured before the asynchronous recommendation lookup.
replace('GameProfiles','''    var url: URL? {
        GameProfile.directory?.appendingPathComponent(
            String(format: "%016llx.cfg", CoverStore.stableHash(windowsPath.lowercased())))
    }''','''    static func stem(_ windowsPath: String) -> String {
        String(format: "%016llx", CoverStore.stableHash(windowsPath.lowercased()))
    }

    var url: URL? {
        GameProfile.directory?.appendingPathComponent(Self.stem(windowsPath) + ".cfg")
    }''')
# The classic library and the live store share the exact Steam merge and sort.
# Only the unfiltered live store can reuse the preceding rebuild's order.
items = '    static func items(installed: [DockGame], owned: [SteamOwnedGame], search: String) -> [Item] {'
replace('SteamGames', items, items + '''
        sortedItems(itemsByID(installed: installed, owned: owned), search: search)
    }

    static func itemsByID(installed: [DockGame], owned: [SteamOwnedGame]) -> [Int: Item] {''')
search = '        let text = search.trimmingCharacters(in: .whitespaces)'
replace('SteamGames', search, '''        return byID
    }

    static func sortedItems(_ byID: [Int: Item], search: String) -> [Item] {
''' + search)
# Old Steam entries can hold a previous catalog title. Only an explicit
# rename overrides localization. Choosing the current catalog name resets it.
replace('Library', '    var steamAppID: Int?', '''    var steamAppID: Int?
    var hasCustomSteamTitle: Bool?''')
replace('BCDLiveStore', '    private var lastSteamNames:', '    private(set) var lastSteamNames:')
replace('BCDGamePageLive', '                change(game) { $0.title = name }',
        '''                change(game) { entry in
                    if let id = entry.steamAppID, name != entry.title {
                        entry.hasCustomSteamTitle = name == BCDLiveStore.shared.lastSteamNames[id] ? nil : true
                    }
                    entry.title = name
                }''')
replace('BCDLiveStore',
        '        game.searchAliases = BCDSteamNames.aliases(item.id,raw:item.owned?.name,installed:installed?.name,alternate:entry?.title)',
        '''        var alternate = entry?.title
        if let entry, entry.hasCustomSteamTitle == true {
            game.title = entry.title
            alternate = item.name
        }
        game.searchAliases = BCDSteamNames.aliases(item.id, raw: item.owned?.name, installed: installed?.name, alternate: alternate)''')
# Duo's folded search can lose a literal substring when a renamed Steam
# game's catalog title becomes an alias. Recheck only that title on a miss.
duo = read('BCDLibraryView').split('struct BCDDuoLibraryView: View {', 1)[1]
title_filter = '            list=list.filter { $0.store == .steam ? search.matches($0.title,aliases:$0.searchAliases) : $0.title.localizedCaseInsensitiveContains(words) }'
if duo.count(title_filter) != 1:
    raise ValueError('Expected one Duo library search')
replace('BCDLibraryView', duo, duo.replace(title_filter, '''            #if !IDECK_PREVIEW
            let catalogNames = (store.actions as? BCDLiveStore)?.lastSteamNames
            #endif
            list = list.filter { game in
                guard game.store == .steam else { return game.title.localizedCaseInsensitiveContains(words) }
                if search.matches(game.title, aliases: game.searchAliases) { return true }
                #if !IDECK_PREVIEW
                if let id = game.deckSteamID, let name = catalogNames?[id], name != game.title {
                    return name.localizedCaseInsensitiveContains(search.original)
                }
                #endif
                return false
            }'''))
# A catalog refresh can change setting.value while the text field keeps
# its draft. An unchanged draft must not become a custom Steam title.
replace('BCDGamePage', 'BCDGameTextPage(setting: setting, prompt: prompt,',
        '''BCDGameTextPage(setting: setting, prompt: prompt,
                                    steamTitle: game.store == .steam && id == "title",''')
replace('BCDGamePage', '    @State private var draft: String\n',
        '    @State private var draft: String\n    @State private var originalSteamTitle: String?\n')
replace('BCDGamePage', '    init(setting: BCDGameSetting, prompt: String, save:',
        '    init(setting: BCDGameSetting, prompt: String, steamTitle: Bool, save:')
replace('BCDGamePage', '''        _draft = State(initialValue: setting.value)
    }''', '''        _draft = State(initialValue: setting.value)
        _originalSteamTitle = State(initialValue: steamTitle ? setting.value : nil)
    }

    private func commit() {
        let trim = CharacterSet.whitespacesAndNewlines
        if let originalSteamTitle, draft.trimmingCharacters(in: trim) == originalSteamTitle.trimmingCharacters(in: trim) {
            cancel()
        } else {
            save(draft)
        }
    }''')
replace('BCDGamePage', 'Button("Save") { save(draft) }', 'Button("Save", action: commit)')
replace('BCDGamePage', '.bcdFocusable("game.panel.save", cornerRadius: 27) { save(draft) }',
        '.bcdFocusable("game.panel.save", cornerRadius: 27, action: commit)')
replace('BCDLiveStore','    let store = BCDStore()', '''    let store = BCDStore()
    private let deckBadges = DeckSteamBadges()
    private var deckOrder = DeckSteamOrder()''')
replace('BCDLiveStore','        store.inGame = running','''        store.inGame = running
        if running { deckBadges.pause() }''')
replace('BCDLiveStore','            art.removeAll()','''            art.removeAll()
            deckOrder = DeckSteamOrder()
            lastSteamNames = [:]''')
replace('BCDLiveStore','        for item in SteamGamesRules.items(installed: SteamGamesModel.shared.games, owned: owned, search: "") {',
        '''        var badges: [DeckSteamBadges.Query] = []
        let merged = SteamGamesRules.itemsByID(installed: SteamGamesModel.shared.games, owned: owned)
        let items = deckOrder.items(merged, previousNames: lastSteamNames, key: { ($0.name, $0.installed != nil) }) {
            SteamGamesRules.sortedItems(merged, search: "")
        }
        for item in items {''')
replace('BCDLiveStore','        games.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }',
        r'        deckOrder.sort(&games, title: \.title)')
replace('BCDLiveStore','steamGame(item, entry: steamEntries[item.id], owned:',
        'steamGame(item, entry: steamEntries[item.id], badges: &badges, owned:')
replace('BCDLiveStore','private func steamGame(_ item: SteamGamesRules.Item, entry: LibraryEntry?, owned:',
        'private func steamGame(_ item: SteamGamesRules.Item, entry: LibraryEntry?, badges: inout [DeckSteamBadges.Query], owned:')
section('BCDLiveStore','        game.recommended = GameRecommendations.match(windowsPath: folder, steamAppID: item.id,',
        '        let pictures = steamArt(item.id, owned: owned)', '''        let query = DeckSteamBadges.Query(id: game.id, appID: item.id, folder: folder,
                                          profile: entry?.windowsPath ?? folder, installed: installed?.installed == true)
        badges.append(query)
        if let cached = deckBadges.cached(query) {
            game.recommended = cached.recommended
            game.autoTuned = cached.autoTuned
        }
''')
replace('BCDLiveStore','        if store.games != games { store.games = games }','''        // Equatable ignores canonical spelling, but the catalog can distinguish it.
        let previousGames = store.games
        if previousGames != games || games.indices.contains(where: { i in
            !DeckCatalog.sameSpelling(previousGames[i].title, games[i].title)
                || !DeckCatalog.sameAliases(previousGames[i].searchAliases, games[i].searchAliases)
        }) { store.games = games }
        deckBadges.refresh(badges) { [weak self] flags in
            self?.store.applySteamBadges(flags)
        }''')
replace('BCDStore','    private var storage: [BCDGame] = []','''    private var storage: [BCDGame] = []
    #if !IDECK_PREVIEW
    func applySteamBadges(_ flags: [String: DeckSteamBadges.Flags]) {
        guard !inGame, !flags.isEmpty else { return }
        objectWillChange.send()
        for i in storage.indices where storage[i].store == .steam {
            guard let update = flags[storage[i].id] else { continue }
            storage[i].recommended = update.recommended
            storage[i].autoTuned = update.autoTuned
            deck.progress(storage[i])
        }
    }
    #endif''')
# Install and repair have the same SwiftUI list identity. Present the newest
# result per game, including when restoring an older history with duplicates.
replace('BCDLiveStore','        let today = finished.filter { Calendar.current.isDateInToday($0.finished) }',
        '''        var finishedIDs = Set<String>()
        let today = finished.filter { Calendar.current.isDateInToday($0.finished) && finishedIDs.insert($0.id).inserted }''')
section('BCDLiveStore','        var games = store.games\n        var changed = false','            let progress = download.progress','''        var changes: [(index: Int, id: String, state: BCDGameState)] = []
        for (appID, download) in account.downloads {
            guard let i = store.deck.indexOfSteam(appID), store.games.indices.contains(i) else { continue }
''')
replace('BCDLiveStore','''            if games[i].state != nextState {
                games[i].state = nextState
                changed = true
            }
        }
        if changed { store.games = games }''','''            if store.games[i].state != nextState {
                changes.append((i, BCDLiveID.steam(appID), nextState))
            }
        }
        store.applyTransferProgress(changes)''')
target='        items.append(BCDMenuItem(id: "page", title: "Game page", symbol: "info.circle",'
replace('BCDMenu',target,'''        let pinned = store.deck.collections.favorites.contains(game.id)
        items.append(BCDMenuItem(id: "deck.favorite", title: pinned ? "取消收藏" : "加入收藏",
                                 symbol: pinned ? "star.slash" : "star",
                                 run: { [weak store] in store?.deck.changeCollections { $0.toggle(game.id) } }))
'''+target)
replace("BCDLibraryView","private struct BCDLibraryItchTool: View","struct BCDLibraryItchTool: View")
replace("BCDMenu","    var openPage: ((BCDGame) -> Void)?","    var openPage: ((BCDGame) -> Void)?\n    var deckArrange: ((BCDGame) -> Void)?")
replace("BCDMenu", target, """        if deckArrange != nil {
            items.append(BCDMenuItem(id:"deck.arrange",title:"管理合集",symbol:"rectangle.stack",
                                     run:{ [weak self] in self?.deckArrange?(game) }))
        }
"""+target)
replace("BCDMenu", '"home.recent.", "home.continue."', '"home.recent.", "home.favorites.", "home.continue."')
# The same planner runs on the device, in previews and in the Core tests.
section("BCDPresentFXLive","// Per-title, session-only geometry.","/// These files contain sizes", "")

# The presentation model still owns the safety prompts, option screens and
# modal controller stack. Remove both original game page layouts.
replace("BCDGamePage", """                    if BCDInterfaceDesign.isEdition {
                        editionPage(game, m)
                    } else {
                        backdrop(game, m)
                        if m.upright { upright(game, m) } else { landscape(game, m) }
                    }""","""                    DeckDetails(game:game,model:model,embedded:embeddedInNavigation,
                                from:from,options:hasOptions,close:close,configure:{ openOptions(.main) },
                                tune:{ openOptions(.tuningShortcut) },
                                achievements:{ achievements=$0 },restoreControls:installButtons)""")
section("BCDGamePage","    // MARK: Art\n","    private var gone: some View", "")
section("BCDGamePage","    // MARK: The game, its actions and the lines under them",
        "    /// The controller's hints along the bottom", "")
replace("BCDGamePage","        // A child cover's buttons are in force.",
        '        guard !focus.ownsLayer("ideck.fx."), !focus.ownsLayer("ideck.collection.") else { return }\n        // A child cover\'s buttons are in force.')


replace("MadeiraApp","    init() {\n        // Retire","""    init() {
        StikJITHelper.stageSocialClubSpace()
        // BCDChinese is the local build's embedded, signed startup component.
        // Reserve launch memory before any artwork or the native catalog loads.
        // A standalone simulator preview has no engine and does not enter here.
        if let bootstrap = NSClassFromString("IDeckEngineStartup") as? NSObject.Type {
            _ = bootstrap.init()
        }
        DeckFEXOptions.captureInheritedEnvironment()
        // Retire""")
# Retire the template mark and the intermediate, theme-coloured setup
# tiles. All ten routes below retain their own labels and actions.
section("BCDStyle", "/// The BCD logo (", "/// The main action:", "")
for side in (84, 72):
    replace("BCDSetupView", f'BCDLogoMark(size: {side})',
            f'DeckMark(decorative: false).frame(width: {side}, height: {side})')
section("BCDSetupView", "    private func header(_ title: String, symbol: String)",
        "    private func primary(", "")
replace("BCDSettingsAbout",'BCDLogoMark(size: layout == .pad ? 72 : 60)',
        'DeckMark().frame(width:layout == .pad ? 72 : 60,height:layout == .pad ? 72 : 60)')
replace("BCDSettingsAbout",'Text("BCD").font(BCDStyle.title(', 'Text(verbatim:"GLaDiOS").font(BCDStyle.title(')
replace("BCDSettingsAbout",'            .accessibilityElement(children: .combine)\n            BCDSettingsGroup {',
        '''            .accessibilityElement(children: .combine)
            #if !IDECK_PREVIEW
            DeckInstallCheck()
            #endif
            BCDSettingsGroup {''')
replace("BCDSettingsAbout",'                BCDEyebrow(text: "Credits").padding(.leading, 4)', '''                BCDEyebrow(text: "项目与许可").padding(.leading, 4)
                Text(verbatim:"GLaDiOS 由 GeekerwanLab 独立维护，基于下列开源项目开发。")
                    .font(.subheadline).foregroundStyle(BCDStyle.textSoft)''')
# BCDAboutCreditsLive already presents LICENSE-BCD.md 4(b) verbatim, with
# its upstream link. Only the context label needs to be distinct from GLaDiOS.
assert 'Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)' in read("Library")
assert 'BCDCredit()' in read("BCDSettingsLive")
replace("Library",'Text("BCD").font(.body.weight(.semibold))',
        'Text(verbatim:"上游项目").font(.body.weight(.semibold))')


replace("BCDSettings",'    @Published var allQuery = ""','''    @Published var allQuery = ""
    @Published var deckQuery = ""
    @Published var deckSearchRequest = 0''')
replace("BCDSettings","selected = section ?? BCDSettingsSection.allCases[0]",
        "selected = section ?? DeckSettingsTab.recommended.groups.first?.items.first ?? .graphics")
replace("BCDSettings","        BCDSettingsSection.allCases.filter { $0 != .developer || developerShown }",
        r"        directoryGroups.flatMap(\.items)")
replace("BCDSettings","        if section == .developer { developerShown = true }",
        '''        if section == .developer { developerShown = true }
        #if IDECK_PREVIEW
        if let query=UserDefaults.standard.string(forKey:"DeckDirectoryQuery") {
            deckQuery=query
            selected=visibleSections.first ?? selected
        }
        #endif''')
replace("BCDSettings","    private func enter(_ section: BCDSettingsSection, first: String?) {",
        """    private func enter(_ section: BCDSettingsSection, first: String?) {
        if !deckQuery.isEmpty && !visibleSections.contains(section) { deckQuery="" }
        let first = section == selected ? directoryMatch(in: navigationOrder) ?? first : first""")
replace("BCDSettings",'''                Spacer(minLength: 12)
                doneButton
            }
            .padding(.horizontal, layout.gutter)''',
        '''                Spacer(minLength: 12)
                DeckSettingsLanguage().frame(maxWidth: 220)
                doneButton
            }
            .padding(.horizontal, layout.gutter)''')
section("BCDSettings","    private var sidebar: some View {","    // MARK: Upright: the list, then a section over it",
        """    private var sidebar: some View { DeckSettingsDirectory(compact:false, showsLanguage:false) }

""")
section("BCDSettings","    private var portraitList: some View {","    // MARK: Bars and buttons",
        """    private var portraitList: some View { DeckSettingsDirectory(compact:true) }

""")
# Keep the native split view and its persistent detail. Use the same
# directory on both sides of a fold, including search, tabs and language.
section("BCDSettings","    private func sidebar(mode: BCDSettingsNavigator.Mode) -> some View {",
        "    private func detail(mode: BCDSettingsNavigator.Mode) -> some View {",
        '''    private func sidebar(mode: BCDSettingsNavigator.Mode) -> some View {
        DeckSettingsDirectory(compact: mode == .stacked)
            .background { BCDBackdrop() }
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
    }

''')
# A landscape phone's 228-point sidebar cannot fit the language control
# and a readable directory at accessibility sizes. Reuse the drill-down
# navigation, including its controller return path, for those sizes.
replace("BCDSettings", "    private var mode: BCDSettingsNavigator.Mode { layout == .phonePortrait ? .stacked : .split }",
        r'''    @Environment(\.dynamicTypeSize) private var settingsType
    private var mode: BCDSettingsNavigator.Mode {
        let singleColumn = layout == .phonePortrait || (layout == .phoneLandscape && settingsType.isAccessibilitySize)
        return singleColumn ? .stacked : .split
    }''')
replace("BCDSettings", "if layout == .phonePortrait { stacked } else { split }",
        "if mode == .stacked { stacked } else { split }")
replace("BCDSettings",'Text("Settings").font(BCDStyle.title(BCDInterfaceDesign.isEdition ? (layout == .pad ? 41 : 27) : (layout == .pad ? 30 : 22)))',
        'DeckMark().frame(width:30,height:30).offset(y:2)\n                Text("设置").font(.system(size:layout == .pad ? 27 : 22,weight:.bold))')
replace("BCDSettings",'Text("Settings").font(BCDStyle.title(BCDInterfaceDesign.isEdition ? 42 : 30))','Text("设置").font(.title.bold())')
replace("BCDSettings",'Text(section.title).font(BCDStyle.title(layout == .pad ? 32 : 24))',
        'Text(verbatim:section.deckLabel.0).font(.system(size:layout == .pad ? 28 : 23,weight:.bold))')
replace("BCDSettings",'Text(section.summary).font(BCDStyle.body(layout == .pad ? 16 : 14))',
        'Text(verbatim:section.deckLabel.1).font(.subheadline)')
replace("BCDSettings","        .bcdEdgeBack(when: { model.canGoBackFromEdge }, perform: model.backFromEdge)",
        """        .statusBarHidden(true)
        .bcdEdgeBack(when: { model.canGoBackFromEdge }, perform: model.backFromEdge)
        .accessibilityAction(.escape) { model.back() }""")
# The sidebar handles empty search results. Leave the open detail mounted
# even while the current query has no matches (for example, during sign-in).
replace("BCDSettings","            .accessibilityHidden(model.confirm != nil)\n            if let question = model.confirm {\n",
        "            .accessibilityHidden(model.confirm != nil || model.reading != nil || model.controllersShown)\n            if let question = model.confirm {\n")
replace("BCDSettings","            .padding(.horizontal, 10).frame(height: 36)",
        "            .padding(.horizontal, 10).frame(minHeight: 44)")
# Keep the joint import set for renderer detection. The static table is
# visited first, so a library in both tables is never delay-only. A delayed
# NVIDIA Vulkan call (e.g. Streamline in a D3D game) is not a launch
# requirement. Assess each importer before de-duplication and localization.
replace("BCDGraphicsScan", "        var imports: Set<String>   // lowercased DLL names, static and delay-load",
        """        var imports: Set<String>   // lowercased DLL names, static and delay-load
        var delayOnly = Set<String>()""")
replace("BCDGraphicsScan", "                if !name.isEmpty { info.imports.insert(name) }",
        """                if !name.isEmpty {
                    let first = info.imports.insert(name).inserted
                    if stride == 32 && first { info.delayOnly.insert(name) }
                }""")
replace("BCDReadinessCore", "    var imports: Set<String>\n}",
        "    var imports: Set<String>\n    var delayOnly = Set<String>()\n}")
replace("BCDReadinessCore", "is64: info.is64, imports: info.imports))",
        "is64: info.is64, imports: info.imports, delayOnly: info.delayOnly))")
# Retain the verified 64-bit Black Myth Streamline exception for older builds.
replace("BCDReadinessCore", "mainPath: String? = nil) -> [BCDReadinessFinding] {",
        "mainPath: String? = nil, steamAppID: Int? = nil) -> [BCDReadinessFinding] {")
replace("BCDReadinessCore", 'if complete && name == "nvlowlatencyvk.dll" && !files.contains(name) {',
        '''if complete && name == "nvlowlatencyvk.dll" && !m.delayOnly.contains(name) && !files.contains(name) &&
                   !(steamAppID == 2358720 && m.is64 && m.file.lowercased() == "sl.common.dll") {''')
replace("BCDReadinessLive", "mainPath: entry.launchRelativePath))",
        "mainPath: entry.launchRelativePath, steamAppID: entry.steamAppID))")
replace("BCDReadinessLive", "let title = entry.title, main = Self.mainFile(entry)",
        "let steamAppID = entry.steamAppID, title = entry.title, main = Self.mainFile(entry)")
replace("BCDReadinessLive", "complete: result.complete, mainFile: main, mainPath: mainPath)",
        "complete: result.complete, mainFile: main, mainPath: mainPath, steamAppID: steamAppID)")

# Keep a localized display title independent of the game path and identity.
live = "BCDSessionLive"
replace(live, "    static func game(for entry: LibraryEntry?, dockAppID: Int?) -> BCDGame {", '''    static func displayTitle(_ entry: LibraryEntry?, override: Int? = nil) -> String {
        if let id = override ?? entry?.steamAppID {
            return BCDSteamNames.title(id,entry?.title ?? "Steam",SteamOwnedLibrary.shared.game(id)?.simplifiedName)
        }
        guard let entry else { return "游戏" }
        return entry.desktop == true ? "Windows 桌面" : entry.title
    }
    static func game(for entry: LibraryEntry?, dockAppID: Int?) -> BCDGame {''')
replace(live,'        let title = entry.map { $0.desktop == true ? "Windows desktop" : $0.title } ?? "Game"', '        let title = displayTitle(entry,override:dockAppID)')
replace(live,'''        guard let entry = model.activeEntry else { return "Game" }
        return entry.desktop == true ? "Windows desktop" : entry.title''','''        BCDLiveSessionArt.displayTitle(model.activeEntry)''')

shop="BCDStoreCatalogView"
# The library owns installation, filters and multi-store account management.
# This adapter keeps both Steam Deck and Duo tab entry points.
files[shop]=read(shop).split("struct BCDStoreCatalogView:",1)[0].split("import SwiftUI",1)[0]+"""import SwiftUI

struct BCDStoreCatalogView: View {
    var searchRequest: Int = 0
    var body: some View { DeckStore(searchRequest:searchRequest) }
}
"""
for word,zh in [("Runs well","运行良好"),("Runs with issues","可运行，有问题"),("Doesn’t start","无法启动"),("Mixed results","测试结果不一")]:
    replace("BCDCompatibilityCore",'return "'+word+'"','return "'+zh+'"')

# GLaDiOS JIT. The engine's existing authenticated attach, allocation and detach
# path stays intact. Only the Play button owns the automatic transport.
replace('MadeiraApp','                    JITNetworkShortcut.shared.restoreLeftover()', '''                    DeckJITNetwork.bootIfNeeded()
                    JITNetworkShortcut.shared.restoreLeftover()''')
replace('MadeiraApp','                .onOpenURL { url in if !JITNetworkShortcut.shared.handle(url)', '''                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in DeckJITNetwork.shared.enteredBackground() }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in DeckJITNetwork.shared.active() }
                .onOpenURL { url in if !DeckJITNetwork.shared.handle(url), !JITNetworkShortcut.shared.handle(url)''')
replace('JITSetup','    func enable(completion:', '    func enable(forPlay: Bool = false, completion:')
replace('JITSetup','        ensureLoopback(then: { [weak self] restoreOnFailure, loopbackAnswered in', '''        if DeckJITNetwork.shared.managesPlay {
            let transport = DeckJITNetwork.shared
            busy = true
            status = "正在连接本机 JIT 通道…"
            transport.prepare(forPlay ? .play : .manual, then: {
                self.busy = false
                self.enableResolved(loopbackAnswered: true) { result in
                    switch result {
                    case .success:
                        transport.attached(forPlay:forPlay)
                        completion(result)
                    case .failure:
                        transport.finish(reason: "jit.failed") { _ in completion(result) }
                    }
                }
            }, stopped: { message in
                self.busy = false
                self.status = nil
                self.error = message
                self.connectionProblem = .vpn
                completion(.failure(NSError(domain: "GLaDiOSVPN", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: message])))
            })
            return
        }
        ensureLoopback(then: { [weak self] restoreOnFailure, loopbackAnswered in''')
replace('ContentView','        jitCoordinator.enable { result in', '        jitCoordinator.enable(forPlay: launchAfterJIT != nil) { result in')
replace('ContentView','        if StikJITHelper.ready { return true }','''        if StikJITHelper.ready {
            DeckJITNetwork.shared.adoptIfNeeded()
            return true
        }''')
replace('ContentView','            launchAfterJIT = launch','''            if DeckJITNetwork.shared.busy || launchAfterJIT != nil {
                logStore.log("[ideck-jit] a launch is already waiting")
                return false
            }
            launchAfterJIT = launch''')
replace('ContentView','            logStore.log("[jit-on-play] JIT did not come on: the game was not started")',
'''            DeckJITNetwork.shared.finish(reason:"launch.canceled")
            logStore.log("[jit-on-play] JIT did not come on: the game was not started")''')
# Planning and logging must see the same pre-install values. Read only after
# applyRequest, which can reset the registry since the web component preflight.
replace('DockInstallers', '''        let registry = [SteamInstallRun.Hive.machine: "system.reg", .user: "user.reg"].mapValues {
            (try? String(contentsOf: prefix.appendingPathComponent($0), encoding: .utf8)) ?? ""
        }''', '''        let records = DeckInstallRecords(found, prefix: prefix)''')
replace('DockInstallers', 'done: { DockInstallScripts.marked($0, in: registry[$0.hive] ?? "") }',
        'done: records.marked')
replace('DockInstallers', 'let recorded = DockInstallScripts.recorded(run, in: registry[run.hive] ?? "")',
        'let recorded = records.value(run)')
# Explicit Windows registry views in EA's install scripts must not be
# mirrored. The standard script reader and Run Process markers stay as-is.
replace('DockInstallers', 'static func parse(script: Data, installDir: String, language: String) -> Parsed {',
        '''static func parse(script: Data, installDir: String, language: String,
                      resolveHive: (String) -> (SteamInstallRun.Hive, String)? = SteamInstallScripts.hive) -> Parsed {''')
replace('DockInstallers', 'SteamInstallScripts.hive(raw.key), validKey(key)',
        'resolveHive(raw.key), validKey(key)')
replace('DockInstallers', 'static func addMissing(_ values: [SteamInstallRegistryValue], in text: String, now: Int)',
        'static func addMissing(_ values: [SteamInstallRegistryValue], in text: String, now: Int, exactViews: Bool = false)')
replace('DockInstallers', '            for key in views(value) {',
        '            for key in exactViews ? [value.key] : views(value) {')
registry = '            if !DockInstallers.installsOnly, SteamSignIn.flag("MADEIRA_DOCK_REGISTRY_REPAIR", default: true) {'
replace('ContentView', registry, '''            if !DockInstallers.installsOnly, DockInstallers.script == nil,
               DeckPartnerPlan.usesInstalledEABrowser(app: game.id, ea: DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption)) {
                do {
                    if try DeckEAInstallPath.prepare(game, drive: MadeiraDock.drive, prefix: MadeiraDock.prefix) > 0 {
                        logStore.log("[game-libraries] registered EA install folder from Steam script")
                    }
                } catch {
                    logStore.log("[game-libraries] EA install folder left unchanged")
                }
            }
''' + registry)
# Dock has already removed the previous batch and atomically written this start's
# script by the time Wine migrates the prefix. Only the Dock call site can opt in.
replace('ContentView', '            runWineFullSequence(profile: profile)',
        '''            runWineFullSequence(profile: profile, keepInstallScript: DockInstallers.script != nil,
                                dockGame: DockInstallers.installsOnly ? nil : game.id, dockTuned: dockTuned,
                                dockEA: DeckPartnerPlan.usesEA(options, app: game.id, selected: launchOption))''')
# Profile and installer settings are resolved here, before JIT allocation.
replace('ContentView', '            let dockLaunch = MadeiraDock.takeLaunchRequest()',
        '''            let dockLaunch = MadeiraDock.takeLaunchRequest()
            // Wine reads the user DLL list later. Stage the selected game
            // for that final merge and clear stale requests on other starts.
            DeckLibraryRequest.current.stage(app: dockLaunch.dock ? dockGame : nil, ea: dockEA)
            if dockLaunch.dock, let dockGame {
                do {
                    let launcher = dockEA ? BCDLauncherSpec.eaApp.launcherOnlyConfig : []
                    let displayPixels = DeckDisplayPolicy.game(profile?.resolution).map { $0.w * $0.h }
                    if try DeckPartnerPlan.prepareSession(app: dockGame, ea: dockEA, launcher: launcher,
                                                          tuned: dockTuned, installing: keepInstallScript,
                                                          displayPixels: displayPixels,
                                                          originalAllowsReserve: {
                        guard gameConfigReady else { return false }
                        guard let profile else { return true }
                        return DeckPartnerPlan.allowEAReturnReserve(entry: profile.gameConfigText,
                            profileURL: GameProfile(windowsPath: profile.windowsPath).url)
                    }) {
                        logStore.log("[game-libraries] applied session settings")
                    }
                } catch {
                    logStore.log("[game-libraries] could not prepare session settings")
                }
            }''')
replace('ContentView', 'let upgrade = try BCDWineUpgrade.prepareForLaunch()',
        'let upgrade = try BCDWineUpgrade.prepareForLaunch(keepInstallScript: keepInstallScript)')
replace('ContentView', '            // A library entry\'s launch profile (executable, arguments, x87',
        '''            // Prepare the same font for desktop, installer, Steam and local sessions.
            do {
                try DeckFontBridge.install()
            } catch {
                logStore.log("[windows-fonts] unavailable")
            }
            // A library entry's launch profile (executable, arguments, x87''')
upgrade = 'WineRuntime/BCDWineUpgrade'
for arg in ('applicationSupport: URL? = nil', 'applicationSupport: URL'):
    replace(upgrade, arg + ',\n        now: Date = Date()\n    ) throws -> Report {',
            arg + ',\n        keepInstallScript: Bool = false,\n        now: Date = Date()\n    ) throws -> Report {')
replace(upgrade, '                           applicationSupport: appSupport,\n                           now: now)',
        '                           applicationSupport: appSupport,\n'
        '                           keepInstallScript: keepInstallScript,\n                           now: now)')
replace(upgrade, 'cleanTransientDriveFiles(in: prefix)',
        'cleanTransientDriveFiles(in: prefix, keepInstallScript: keepInstallScript)')
replace(upgrade, 'func cleanTransientDriveFiles(in prefix: URL)',
        'func cleanTransientDriveFiles(in prefix: URL, keepInstallScript: Bool)')
replace(upgrade, '        for name in transientDriveFiles {',
        '''        for name in transientDriveFiles {
            if keepInstallScript && name == "bcd-dock-installers.cmd" { continue }''')
# Complete store I/O and present unresolved cloud choices before opening a local tunnel.
replace('ContentView','''        // All deferred starts must be based on the original saved settings.
        guard jitReadyForLaunch(entry: originalProfile?.id,
                                then: { startDock(game, compactPool: compactPool, profile: originalProfile) }) else { return }''',
'''        guard launchAfterJIT == nil, !DeckJITNetwork.shared.busy, !DeckPartnerInstaller.shared.busy else { return }''')
# Make the normal admission checks before replacing a Play. A paused Steam
# session cannot check cloud saves or resolve an uncached launch option.
dockEntry = '    private func startDock(_ game: DockGame, compactPool: Bool, profile originalProfile: LibraryEntry? = nil'
replace('ContentView', dockEntry + ') {', dockEntry + ', requestedAt: Double? = nil) {')
dockCloud = '        guard cloudClear(game.id, name: dockTitle, retry: { startDock(game, compactPool: compactPool, profile: originalProfile) }) else { return }'
replace('ContentView', dockCloud + '\n', '')
replace('ContentView', '            guard cloudClear(appID, name: entry.title, retry: { launchLibraryEntry(entry) }) else { return }\n', '')
replace('ContentView', '        startLibraryEntry(entry)\n    }',
        '''        if let appID = entry.steamAppID {
            let retry = { launchLibraryEntry(entry) }
            guard DeckDockRequest.canCheckSteam(now: ProcessInfo.processInfo.systemUptime, retry: retry),
                  cloudClear(appID, name: entry.title, retry: retry) else { return }
        }
        startLibraryEntry(entry)
    }''')
# Both the ordinary iPhone/iPad shell and the optional Duo shell use this
# presenter. A prompt on the Duo-only controller menu leaves other phones waiting.
replace("BCDLiveFrontEnd", '            .sheet(item: sheetShown, onDismiss: appSheetClosed) { sheet in screen(sheet) }',
'''            .sheet(item: sheetShown, onDismiss: appSheetClosed) { sheet in screen(sheet) }
            .modifier(DeckPartnerPrompt(focus: focus))''')
replace('ContentView','''            let options = await SteamOwnedLibrary.shared.launchOptions(appID: game.id)
            let installFolder''','''            let installFolder''')
replace('ContentView','''        let profile = originalProfile.map { BCDLocalFXLive.session($0) }''',
'''        // Waiting for a previous handoff counts towards this Play's 60 seconds.
        let since = requestedAt ?? ProcessInfo.processInfo.systemUptime
        guard DeckDockRequest.canCheckSteam(now: since, retry: {
            startDock(game, compactPool: compactPool, profile: originalProfile, requestedAt: since)
        }) else { return }
''' + dockCloud + '''
        let request = DeckDockRequest()
        DockStartScreen.launchGate.begin(now: since)
        Task { @MainActor in
            guard request.resumeIfCurrent() else { return }
            let options = await SteamOwnedLibrary.shared.launchOptions(appID: game.id)
            guard request.resumeIfCurrent() else { return }
            let needsWeb = await DeckPartnerInstaller.needsWeb(game, options:options, profile:originalProfile)
            guard request.resumeIfCurrent() else { return }
            DockStartScreen.launchGate.end()
            guard !Task.isCancelled, library.current == nil, wine_process_is_running() == 0,
                  wineserver_is_running() == 0, launchAfterJIT == nil else { return }
            guard DeckPartnerInstaller.shared.prepare(game, title:dockTitle, needsWeb:needsWeb,
                    retry:{ startDock(game, compactPool:compactPool, profile:originalProfile) }) else { return }
            DeckJITNetwork.record("steam.preflight.done")
            let play = {
                guard request.resumeIfCurrent() else { return }
                startPreparedDock(game, compactPool:compactPool, profile:originalProfile, options:options,
                                  dockTitle:dockTitle, request:request)
            }
            guard jitReadyForLaunch(entry:originalProfile?.id, then:play) else { return }
            play()
        }
    }

    private func startPreparedDock(_ game: DockGame, compactPool: Bool, profile originalProfile: LibraryEntry?,
                                   options: [SteamLaunchOption]?, dockTitle:String, request:DeckDockRequest) {
        let profile = originalProfile.map { BCDLocalFXLive.session($0) }''')
replace('ContentView','''        Task { @MainActor in
            // Resolve the original config.launch key''','''        Task { @MainActor in
            guard request.resumeIfCurrent() else { return }
            // Resolve the original config.launch key''')
replace('ContentView', '            await SteamOwnedLibrary.shared.prepareDock()',
        '            guard await request.prepareSteam() else { return }')
replace('ContentView','''        func fail(_ error: Error) {
            DockStartScreen.launchGate.end()''','''        func fail(_ error: Error) {
            DeckJITNetwork.shared.finish(reason:"steam.preflight.failed")
            DockStartScreen.launchGate.end()''')
# The local game path also completes preflight before borrowing a network connection.
replace('ContentView','        guard jitReadyForLaunch(entry: entry.id, then: { startLibraryEntry(entry) }) else { return }\n','')
replace('ContentView','''        guard BCDSteamDesktopLive.preLaunch(&entry, retry: { startLibraryEntry($0) }) else { return }
        let savedEntry = entry''','''        let ready = entry
        guard jitReadyForLaunch(entry: ready.id, then: { startPreparedLibraryEntry(ready) }) else { return }
        startPreparedLibraryEntry(ready)
    }

    private func startPreparedLibraryEntry(_ prepared: LibraryEntry) {
        var entry = prepared
        guard BCDSteamDesktopLive.preLaunch(&entry, retry: { startPreparedLibraryEntry($0) }) else { return }
        var submitted = false
        defer { if !submitted { DeckJITNetwork.shared.finish(reason:"local.preflight.failed") } }
        let savedEntry = entry''')
replace('ContentView','        runWineFullSequence(profile: entry)','        submitted = true\n        runWineFullSequence(profile: entry)')
replace('ContentView','''    private func runWineFullSequence(profile: LibraryEntry? = nil) {
        guard jit_check_debugged()''','''    private func runWineFullSequence(profile: LibraryEntry? = nil, keepInstallScript: Bool = false,
                                     dockGame: Int? = nil, dockTuned: Set<String> = [], dockEA: Bool = false) {
        var accepted = false
        defer { if !accepted { DeckJITNetwork.shared.finish(reason:"sequence.refused") } }
        guard jit_check_debugged()''')
replace('ContentView','        Self.wineSequenceStarted = true','        accepted = true\n        Self.wineSequenceStarted = true')
replace('Library','''    func launchFailed(_ reason: String? = nil, offerJIT: Bool = false) {
        guard current != nil && !sawProcess else { return }''',
'''    func launchFailed(_ reason: String? = nil, offerJIT: Bool = false) {
        guard current != nil && !sawProcess else { return }
        if wine_process_is_running() == 0 { DeckFEXOptions.restoreEnvironment() }
        Task { @MainActor in DeckJITNetwork.shared.finish(reason:"launch.failed") }''')
replace('ContentView','''            WireGuardLoopback.stopRelayAsync()
            JITNetworkShortcut.restoreBlocking()''',
'''            WireGuardLoopback.stopRelayAsync()
            guard DeckJITNetwork.afterDetach() else {
                logStore.uiPaused = false
                DispatchQueue.main.async {
                    bcd_wine_set_ws_log_quiet(0)
                    heartbeat.invalidate()
                    SteamOwnedLibrary.shared.sessionChanged(active: false)
                    LibraryModel.shared.launchFailed("未能确认本地 VPN 已断开。请检查系统 VPN 后重开 GLaDiOS。")
                }
                return
            }
            JITNetworkShortcut.restoreBlocking()
            DispatchQueue.main.async { DeckJITNetwork.record("wine.start") }''')

replace('BCDJIT','''                if BCDJITRules.builtInBlock(platform) == nil { pairingCard }
                vpnCard''','''                if showConnectionFirst { vpnCard }
                if BCDJITRules.builtInBlock(platform) == nil {
                    if !gameLink.thirdParty && (!showConnectionFirst || gameLink.available) {
                        DeckVPNControl(blocked:state.busy)
                    }
                    pairingCard
                }
                if !showConnectionFirst { vpnCard }''')
# System notifications and pairing sheets bypass both localization tables.
# Keep the original URL identifiers, keychain items, logs and protocol fields.
for unit in ('JITPairing','SteamDownloadBackground','BackgroundRun','BCDContent/BCDContentBackground'):
    import re
    def relabel(line):
        if line.lstrip().startswith('//') or '"' not in line: return line
        return re.sub(r'(?<![\w./-])BCD(?![\w-])','GLaDiOS',line)
    files[unit]=''.join(relabel(line) for line in read(unit).splitlines(keepends=True))
replace('BCDSettings','    case .updates: "BCD"','    case .updates: "上游项目"')
replace('BCDScreenshotLive','model.activeEntry?.title ?? "BCD"','model.activeEntry?.title ?? "GLaDiOS"')
replace('BCDSessionCore','name.isEmpty ? "BCD" : name','name.isEmpty ? "GLaDiOS" : name')

replace('BCDJITLive','''        WireGuardLoopback.shared.enabled = on''',
'''        guard !DeckJITNetwork.shared.thirdParty, !DeckJITNetwork.shared.busy else { return }
        WireGuardLoopback.shared.enabled = on
        DeckJITNetwork.shared.refresh()''')
# Keep existing user profiles. Newly exported loopback files show the app name.
replace('JITNetwork','appendingPathComponent("BCD-Loopback.conf")','appendingPathComponent("GLaDiOS-Loopback.conf")')
# First-run guidance for a device that has never installed LocalDevVPN.
replace('Onboarding','        offerLocalDevVPN = !LocalDevVPN.isInstalled',
        '        offerLocalDevVPN = !DeckJITNetwork.shared.available')
replace('BCDSetupView','''        if !JITShortcutFile.supported || !localDevVPNInstalled || getenv("LC_HOME_PATH") != nil {''',
'''        if jitPath != .stikDebug && DeckJITNetwork.shared.embedded {
            note("游戏启动时会自动使用内置 VPN。首次请允许添加「GLaDiOS JIT」配置，JIT 代码区就绪后会自动断开。", symbol:"bolt.shield")
        } else if !JITShortcutFile.supported || !localDevVPNInstalled || getenv("LC_HOME_PATH") != nil {''')
replace('BCDSetupView','''        if JITShortcutFile.supported, localDevVPNInstalled, getenv("LC_HOME_PATH") == nil, JITShortcutFile.url != nil {''',
'''        if DeckJITNetwork.shared.thirdParty || (jit.method == .builtIn && DeckJITNetwork.shared.automatic && DeckJITNetwork.shared.available) {
            model.next()
        } else if JITShortcutFile.supported, localDevVPNInstalled, getenv("LC_HOME_PATH") == nil, JITShortcutFile.url != nil {''')
replace('BCDJIT','''    var localDevVPNInstalled: Bool?''','''    var embeddedVPN = false
    var localDevVPNInstalled: Bool?''')
replace('BCDJITLive','        next.localRouteDetected = LoopbackProbe.vpnInterfaceUp',
'''        next.localRouteDetected = LoopbackProbe.vpnInterfaceUp
        next.embeddedVPN = DeckJITNetwork.shared.embedded && next.resolved == .builtIn''')
replace('BCDJITLive','''            if shortcut.canStart {
                next.fixes.append(.runShortcut)''','''            if next.embeddedVPN || DeckJITNetwork.shared.thirdParty {
                // The native controls are present beside the JIT status.
            } else if shortcut.canStart {
                next.fixes.append(.runShortcut)''')
replace('BCDJIT','''            if state.localDevVPNInstalled == false {''',
'''            if state.embeddedVPN {
                BCDSectionKit.Note(text:"自动管理时，未启动游戏显示「已断开」是正常的。手动测试请先点上方的「连接」。",symbol:"info.circle")
            } else if state.localDevVPNInstalled == false {''')
replace('BCDJIT','''                if let installed = state.localDevVPNInstalled {''',
'''                if !state.embeddedVPN, let installed = state.localDevVPNInstalled {''')
replace('BCDJIT','''                BCDSectionKit.Note(text: state.localRouteDetected ? "Local route detected. Test the connection." : "No compatible local route detected.",
                                   symbol: "network", tone: state.localRouteDetected ? .info : .warn)''','''                if !state.embeddedVPN || state.localRouteDetected {
                    BCDSectionKit.Note(text: state.localRouteDetected ? "Local route detected. Test the connection." : "No compatible local route detected.",
                                       symbol: "network", tone: state.localRouteDetected ? .info : .warn)
                }''')
replace('BCDJIT','''            BCDSectionKit.SwitchRow(title: "Use the JIT shortcut",''','''            if state.embeddedVPN {
                BCDSectionKit.Note(text:"这是旧版外部快捷指令。内置 VPN 自动管理开启时，点「开始游戏」会优先使用内置连接。",symbol:"info.circle")
            }
            BCDSectionKit.SwitchRow(title: "Use the JIT shortcut",''')

# Use the name shown in Settings for both LAN status and NotifyOnline.
# Keep Steam's saved client ID, previous peer and account login name intact.
replace("SwiftSteam/Content/SteamLANPeer", 'static let deviceName = "BCD"', 'static let deviceName = "GLaDiOS"')

from native_zh import localize
pairs=localize(read,files)
import app_version
app_version.integrate(replace, section, pairs)
from artwork import adapt
adapt(read,files,replace,section)
# Explain the selected transport only after the existing localization overlay.
replace("BCDJIT", "    private var state: BCDJITSectionState { backend.state }", """    private var state: BCDJITSectionState { backend.state }
    @ObservedObject private var gameLink = DeckJITNetwork.shared
    private var automaticPlay: Bool {
        state.resolved == .builtIn && gameLink.automatic && gameLink.available && getenv("LC_HOME_PATH") == nil
    }
    private var playInstruction: String {
        if !automaticPlay { return "连接本地 VPN，然后轻点**启用 JIT**。" }
        if gameLink.embedded { return "回到游戏库，轻点**开始游戏**。首次请允许添加「GLaDiOS JIT」配置，以后会自动连接和断开。" }
        if gameLink.usesWireGuard { return DeckVPNPlan.shortcutGuide() + "准备好后回到游戏库，轻点**开始游戏**。" }
        return "回到游戏库，轻点**开始游戏**。GLaDiOS 会通过 LocalDevVPN 连接，JIT 就绪后断开并返回。"
    }""")
replace("BCDJIT",'text: "连接本地 VPN，然后轻点**启用 JIT**。", done: connectionTestPassed)',
    'text: playInstruction, done: connectionTestPassed)')
replace("BCDJIT",'''                .init(id: 3, text: "连接本地 VPN 并轻点**测试**。", done: connectionTestPassed),
                .init(id: 4, text: "轻点**启用 JIT**。GLaDiOS 将使用内置辅助进程，无需打开其他应用。"),''',
'''                .init(id: 3, text: automaticPlay ? "确认上方「自动管理 VPN」已开启。" : "连接本地 VPN 并轻点**测试**。",
                      done: automaticPlay || connectionTestPassed),
                .init(id: 4, text: automaticPlay ? playInstruction : "轻点**启用 JIT**。GLaDiOS 将使用内置辅助进程。"),''')
replace("BCDSetupView",'''        if jitPath != .stikDebug && DeckJITNetwork.shared.embedded {''',
'''        let link = DeckJITNetwork.shared
        if jitPath != .stikDebug && link.embedded && link.automatic {''')
replace("BCDSetupView",'''        } else if !JITShortcutFile.supported || !localDevVPNInstalled || getenv("LC_HOME_PATH") != nil {''',
'''        } else if jitPath != .stikDebug && link.automatic && link.available && !link.usesWireGuard && getenv("LC_HOME_PATH") == nil {
            note("点「开始游戏」时会短暂打开 LocalDevVPN，JIT 就绪后自动断开并返回。", symbol:"network")
        } else if link.thirdParty || link.embedded || !JITShortcutFile.supported || !localDevVPNInstalled || getenv("LC_HOME_PATH") != nil {''')
# The generic freeSpace helper can walk up to an internal parent. Only
# read the registered root and keep the last value for the same mount.
replace("BCDLiveStore", "system.freeExternalBytes = target.flatMap { externalFree[$0.name] }",
        "system.freeExternalBytes = externalSpace(target)")
replace("BCDLiveStore", "        if let target { measureExternal(target.name, MadeiraDock.drive.appendingPathComponent(target.library)) }\n", "")
replace("BCDLiveStore", "        storageKey = key", '''        // Refresh a known mount for a changed download or installation, not for progress ticks.
        if key != storageKey, let volume = externalVolume {
            if store.system.freeExternalBytes != nil { store.system.freeExternalBytes = nil }
            if measuringExternal != nil { remeasureExternal = true }
            else { _ = externalSpace((volume.name, volume.library)) }
        }
        storageKey = key''')
section("BCDLiveStore", "    /// The external drives' free room", '    private var storageKey =', '''    private struct ExternalVolume: Equatable {
        let id: UUID
        let root: URL
        let name: String
        let library: String
    }

    private var externalVolume: ExternalVolume?
    private var measuringExternal: UUID?
    private var remeasureExternal = false

    private func externalSpace(_ target: (name: String, library: String)?) -> Int64? {
        let drives = ExternalDrives.shared
        guard let target, let id = drives.folders.first(where: { $0.name == target.name })?.id,
              let root = drives.mounted[id] else {
            externalVolume = nil
            measuringExternal = nil
            remeasureExternal = false
            return nil
        }
        let volume = ExternalVolume(id: id, root: root, name: target.name, library: target.library)
        let same = externalVolume == volume
        if same && measuringExternal != nil { return store.system.freeExternalBytes }
        externalVolume = volume
        remeasureExternal = false
        let request = UUID()
        measuringExternal = request
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let registered = try? ExternalDrives.externalRoot(for: target.library)?.root
            let values = registered == root ? try? root.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
            ]) : nil
            let free = values?.volumeAvailableCapacityForImportantUsage ?? values?.volumeAvailableCapacity.map(Int64.init)
            DispatchQueue.main.async { [weak self] in
                guard let self, measuringExternal == request else { return }
                measuringExternal = nil
                // Several installs may have finished during this read. Discard it and ask once more.
                if remeasureExternal {
                    _ = externalSpace(target)
                    return
                }
                let current = ExternalDrives.shared.mounted[id] == root ? free : nil
                if store.system.freeExternalBytes != current { store.system.freeExternalBytes = current }
            }
        }
        return same ? store.system.freeExternalBytes : nil
    }
''')
# A failed job can still say notInstalled and retain a different target.
# Only a fresh install has an unambiguous destination and size source.
section("BCDGamePage", "            // A game whose size is not known yet", "            if game.store != .local, let account", '''
            let estimate: Int64?
            switch game.store {
            case .steam: estimate = details.installBytes
            case .epic, .ea: estimate = game.size // manifest or expanded archive, only without a job
            default: estimate = nil
            }
            let internalOnly = details.deckEdition?.value == DeckMacPacks.edition
            let space = download == nil && !(external && internalOnly) ?
                DeckInstallSpace(estimate: estimate, external: external, drive: drive,
                                 deviceFree: system.freeDeviceBytes, externalFree: system.freeExternalBytes) : nil
            installLine = space?.line
''')
section("BCDGamePage", "            if let size, let free = external ?", "            if let warning = details.installWarning", '''            if let warning = space?.warning {
                notes.append(Note(text: warning, warning: true))
            }
''')
replace("BCDGamePage", "if let bytes = details.installBytes { facts.append",
        "if let bytes = details.installBytes, bytes > 0, bytes < Int64.max { facts.append")
# An uninstalled game's generic size can be an install estimate or progress.
replace("BCDGamePage", '''        } else if let bytes = game.size {
            facts.append(BCDGameFact(label: "Download",''', '''        } else if game.state != .notInstalled, let bytes = game.size {
            facts.append(BCDGameFact(label: "Download",''')
replace("BCDGameDLC",r'''let more = size(offer.bytes).map { " (\($0) in all)" }''',r'''let more = size(offer.bytes).map { "（共 \($0)）" }''')

from options import integrate as settings_copy
settings_copy(read,files,replace,section,pairs)
# Native controls also run in the offline preview with no runtime translation hooks.
for unit in ("BCDSettings","BCDSettingsAppearance","BCDSettingsFeedback","BCDComponents"):
    s=read(unit)
    words = {"Done":"完成","Close Settings":"关闭设置","Back":"返回","Close":"关闭",
             "Select":"选择","Settings":"设置","Cancel":"取消","Reset":"重置"}
    for old,new in words.items():
        for lead in ('Text(', 'Button(', 'title: ','.accessibilityLabel(','.navigationTitle(','Label(', ' == .close ? ', ' ? "关闭" : '):
            s=s.replace(lead+'"'+old+'"',lead+'"'+new+'"')
    if unit=="BCDSettings":
        s=s.replace('BCDInterfaceDesign.isEdition ? 10 : 18, style: .continuous','18, style: .continuous')
        s=s.replace('.padding(.horizontal, 18).frame(height: 36)','.padding(.horizontal, 19).frame(minHeight: 44)')
        s=s.replace('BCDSettingsID.done, cornerRadius: 18','BCDSettingsID.done, cornerRadius: 22')
    files[unit]=s
# These are presentation aliases. Files, environment variables and config keys stay intact.
replace("BCDSettingsCore",'("madeira-bcd", "BCD")','("madeira-bcd", "GLaDiOS")')
replace("BCDSettingsCore",'("(?i)madeira", "BCD")','("(?i)madeira", "GLaDiOS")')
replace("BCDSettingsCore",'case .dock: return "BCD Dock"','case .dock: return "GLaDiOS Dock"')
import jit_guidance
jit_guidance.integrate(replace)
import controller
controller.integrate(read,files,replace,section)
import menus
menus.integrate(read,files,replace,section)
for unit,title,key in (("BCDAccounts","Accounts","accounts"),("BCDJIT","JIT","jit"),("BCDDock","BCD Dock","dock")):
    replace(unit, 'BCDSectionKit.Page(title: "'+title+'",',
            'BCDSectionKit.Page(title: BCDSettingsSection.'+key+'.deckLabel.0,')
import play
play.integrate(read,files,replace,section)
import gamepad
gamepad.integrate(read,files,replace,section)
import session_exit
session_exit.integrate(replace)

# Observe a failed EA page callback only when the player opens the menu.
# Keep the file position on the current session, away from logs and reports.
replace('Library', '    private var launchStarted = Date()',
        '''    var deckEALogin: DeckEALoginWindow?
    var deckHotPursuit = false
    private var launchStarted = Date()''')
replace('Library', '        current = nil; activeEntry = nil; menu = false; sessionMessage = ""',
        '''        deckHotPursuit = false
        deckEALogin = nil
        current = nil; activeEntry = nil; menu = false; sessionMessage = ""''')
eaStart = '        let eaInstallerSession = DockInstallers.runsEAAppInstaller'
replace('ContentView', eaStart, '''        let watchEA = !keepInstallScript && DeckPartnerPlan.usesInstalledEABrowser(app: dockGame ?? 0, ea: dockEA)
        LibraryModel.shared.deckEALogin = watchEA ? DeckEALoginWindow(prefix: BCDGameSetup.prefix) : nil
        LibraryModel.shared.deckHotPursuit = watchEA && dockGame == DeckPartnerPlan.hotPursuit
''' + eaStart)
replace('BCDSessionLive', '    private var logShown = false',
        '''    private var logShown = false
    private let deckEALoginStalled = LibraryModel.shared.deckEALogin?.missedCallback() == true''')
quick = '        out.append(BCDMenuSection(id: "quick", rows: ['
replace('BCDSessionLive', quick, '''        if deckEALoginStalled {
            out.append(BCDMenuSection(id: "ea.login", rows: [
                BCDMenuRow(id: "ea.login.notice", title: "EA 登录页未能把结果传回客户端。若窗口仍为空白，可从此菜单退出游戏后重试。请勿连续请求验证码。",
                           symbol: "exclamationmark.triangle", kind: .note(.warm))
            ]))
        }
''' + quick)

# Keep path, identifier and user-defined layout names intact. Localize the
# human-readable part and reserve old generated names when allocating a new one.
replace("BCDTouchCore",'        id == "builtin.xbox" ? "Full controller" : stored','''        switch id {
        case "builtin.xbox": return "完整手柄"
        case "builtin.keyboard": return "电脑键盘"
        case "builtin.leftHanded": return "左手手柄"
        case "builtin.middleSticks": return "摇杆居中"
        case "builtin.handheld": return "掌机手柄"
        case "builtin.retro": return "复古手柄"
        case "builtin.racing": return "赛车手柄"
        case "builtin.small": return "小型手柄"
        default: return stored
        }''')
replace("BCDSettingsLive","BCDControlLayout(id: $0.id, name: $0.name, builtIn: ControlPresetStore.isBuiltIn($0.id))",
        "BCDControlLayout(id: $0.id, name: BCDTouchNames.layoutName(id: $0.id, stored: $0.name), builtIn: ControlPresetStore.isBuiltIn($0.id))")
replace("TouchControlPresets",r'''        while named("Custom Layout \(n)") != nil { n += 1 }
        return "Custom Layout \(n)"''',r'''        while named("自定义布局 \(n)") != nil || named("Custom Layout \(n)") != nil { n += 1 }
        return "自定义布局 \(n)"''')
replace("BCDRecommendedCatalog",'''        guard isStandard, let first = title.first else { return title }
        return first.uppercased() + title.dropFirst()''','''        isStandard ? "没有专属推荐配置的游戏" : title''')
replace("BCDRecommendedCatalog", 'if rule.isStandard { parts = ["Every other game"] }',
        'if rule.isStandard { parts = [deckText("其他游戏", "Every other game")] }')
replace("BCDRecommendedCatalog", r'''static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }''',
        r'''static func count(_ n: Int, _ noun: String) -> String {
        if noun == "line" {
            return n == 1 ? deckText("1 条配置", "1 line") : deckText("\(n) 条配置", "\(n) lines")
        }
        return "\(n) \(noun)\(n == 1 ? "" : "s")"
    }''')
replace("BCDRecommendedCatalogView", 'BCDRecommendedWords.count(rule.notes.count, "note") + " for this rule"',
        r'''deckText("此规则有 \(rule.notes.count) 条说明", BCDRecommendedWords.count(rule.notes.count, "note") + " for this rule")''')
replace("BCDPrefixTools","""struct BCDPrefixCopyItem: Identifiable, Equatable {
    var id: String
    var made: Date?
}""","""struct BCDPrefixCopyItem: Identifiable, Equatable {
    var id: String
    var made: Date?
    var displayTitle:String {
        // Only translate the app's automatic labels on timestamped copies.
        guard id.range(of:#"^\\d{4}-\\d{2}-\\d{2} \\d{2}\\.\\d{2}\\.\\d{2} "#,options:.regularExpression) != nil else { return id }
        let tags=["Before reconfigure":"重置前","Before import":"导入前","Before put back":"还原前"]
        guard let tag=tags[String(id.dropFirst(20))] else { return id }
        return String(id.prefix(19))+" · "+tag
    }
}""")
replace("BCDPrefixTools",'title: item.id,','title: item.displayTitle,')
replace("BCDPrefixTools",r'"要还原副本「\(item.id)」吗？"',r'"要还原副本「\(item.displayTitle)」吗？"')
punit="BCDGameSetup/BCDPrefixToolsLive"
replace(punit,r'''    private nonisolated static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }''',
        r'''    private nonisolated static func plural(_ n: Int, _ word: String) -> String {
        deckText(word == "file" ? "\(n) 个文件" : "\(n) 个存档文件夹",
                 "\(n) \(word)\(n == 1 ? "" : "s")")
    }''')
replace(punit,r'''"Windows user\(info.users.count == 1 ? "" : "s") \(info.users.isEmpty ? "none" : info.users.joined(separator: ", "))."''',
        r'''"Windows 用户为 \(info.users.isEmpty ? "无" : info.users.joined(separator: "、"))。"''')

# Localize built-in themes at the display boundary. JSON, IDs and imported
# names are not part of the interface dictionary and must round-trip intact.
replace("BCDThemeCore", "    var name: String\n", '''    var name: String
    var displayName: String {
        switch id {
        case "bcd-arcade": return name == Self.editionDark.name ? "深蓝橙眼" : "瓷白橙眼"
        case "bcd-violet": return "经典紫"
        case "ocean": return "海蓝"
        case "forest": return "森林"
        case "ember": return "余烬"
        case "rose": return "玫瑰"
        case "graphite": return "石墨"
        case "custom": return name == "My colors" ? "我的配色" : name
        default: return name
        }
    }
''')
# The color wheel updates the preview on every change. Leave the stock palette only once.
replace("BCDTheme", "        useEditionPalette(false)\n        let profile = BCDThemeProfile.generated(main: main)",
        "        if usePaper { useEditionPalette(false) }\n        let profile = BCDThemeProfile.generated(main: main)")
appearance="BCDSettingsAppearance"
replace(appearance,'BCDSettingsChoice(value: $0.id, label: $0.name)','BCDSettingsChoice(value: $0.id, label: $0.displayName)')
replace(appearance,'Text(themes.displayed.name)','Text(themes.displayed.displayName)')
replace(appearance,'themes.displayed.id == "custom" ? "My colors" : themes.displayed.name + " copy"',
        'themes.displayed.id == "custom" ? "我的配色" : themes.displayed.displayName + " 副本"')
replace(appearance,'defaultFilename: "BCD-" + themes.displayed.id',
        'defaultFilename: "GLaDiOS-" + themes.displayed.id.replacingOccurrences(of: "^bcd-", with: "", options: .regularExpression)')
replace("BCDSettingsLive",r'''"\(added) \(added == 1 ? "game" : "games") from \(folder.name) added to your library."''',
        r'''"已从「\(folder.name)」将 \(added) 款游戏添加到游戏库。"''')
# Date and count fragments are joined before SwiftUI sees them. Keep the
# Windows paths and the export timestamp formatter unchanged.
section("BCDStore",'    private static let monthNames = ', '    static func dayWord(', r'''    private static func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    static func shortDate(_ date: Date, now: Date = Date()) -> String {
        let then = civil(date)
        return then.year == civil(now).year ? "\(then.month)月\(then.day)日" : fullDate(date)
    }
    static func fullDate(_ date: Date) -> String {
        let then = civil(date)
        return "\(then.year)年\(then.month)月\(then.day)日"
    }
    static func dateTime(_ date: Date) -> String {
        let then = civil(date)
        return fullDate(date) + " \(two(then.hour)):\(two(then.minute))"
    }
''')
replace("BCDHUDMenu",'title: group.rawValue, rows: rows', 'title: group == .heat ? "温度与电量" : group.rawValue, rows: rows')
replace("BCDGamePage",r'''        var line = version.map { "List \($0)" } ?? "The list"
        if let made { line += " of " + BCDFormat.fullDate(made) }
        line += downloaded ? ", downloaded." : "，已内置于当前版本的 GLaDiOS。"
        if let checked { line += " Checked online \(BCDFormat.ago(checked))." }''',r'''        var line = version.map { "推荐配置清单 \($0)" } ?? "推荐配置清单"
        if let made { line += "（" + BCDFormat.fullDate(made) + "）" }
        line += downloaded ? "，已下载。" : "，内置于当前版本的 GLaDiOS。"
        if let checked { line += "上次联网检查时间为\(BCDFormat.ago(checked))。" }''')
replace("BCDGamePage",r'''            return (nothingOnline ? "No list online yet" : "Offline") + ": using the \(builtIn ? "built-in" : "downloaded") list"''',
    '''            return (nothingOnline ? "暂未发布新清单" : "当前离线") + (builtIn ? "，使用内置清单" : "，使用已下载的清单")''')
replace("BCDGamePage",r'''        if d.cloudReceived > 0 {
            history.append("Received \(BCDGameText.saves(d.cloudReceived)) from \(names.cloud)"
                           + (d.cloudBackedUp > 0 ? ", after backing up the \(BCDGameText.saves(d.cloudBackedUp)) it replaced." : "."))
        }
        if d.cloudSent > 0 { history.append("Sent \(BCDGameText.saves(d.cloudSent)) to \(names.cloud).") }''', r'''        if d.cloudReceived > 0 {
            history.append("已从\(names.cloud)接收 \(BCDGameText.saves(d.cloudReceived))。"
                           + (d.cloudBackedUp > 0 ? "替换前已备份 \(BCDGameText.saves(d.cloudBackedUp))。" : ""))
        }
        if d.cloudSent > 0 { history.append("已上传 \(BCDGameText.saves(d.cloudSent)) 至\(names.cloud)。") }''')
replace("BCDInputPage",'let names = turbo.pad.map(\\.title) + (turbo.mouseLeft ? ["left click"] : []) + (turbo.mouseRight ? ["right click"] : [])',
        'let names = turbo.pad.map(\\.title) + (turbo.mouseLeft ? ["左键"] : []) + (turbo.mouseRight ? ["右键"] : [])')
replace("BCDInputPage",r'''parts.append("\(macros.macros.count) macro" + (macros.macros.count == 1 ? "" : "s"))''',r'''parts.append("\(macros.macros.count) 个宏")''')
# The developer screen formats live input, not static labels. Share the
# formatter with the simulator so a fixture can't hide a missing translation.
replace("BCDControllerHub","    var last: String?\n",r'''    var last: String?
    var deckTestLines: [String] {
        ["上次按键  \(last ?? "无")",
         String(format: "左摇杆  X %+.2f  Y %+.2f", leftX, leftY),
         String(format: "右摇杆  X %+.2f  Y %+.2f", rightX, rightY),
         String(format: "扳机键  L %.2f  R %.2f", leftTrigger, rightTrigger)]
    }
''')
replace("BCDControllerHub",'["up", "up-right", "right", "down-right", "down", "down-left", "left", "up-left"][rawValue]',
        '["上", "右上", "右", "右下", "下", "左下", "左", "左上"][rawValue]')
section("BCDSettingsLive",'        let r = pads.tester.reading\n','    }\n}\n\n// MARK: - All settings',
        '        return pads.tester.reading.deckTestLines\n')
from device_display import integrate as device_display
device_display(replace, section)
import memory_access
memory_access.integrate(replace, section)
import automatic_fx
automatic_fx.integrate(replace, section)
import stores
stores.integrate(read, files, replace, section)
import frame_generation
frame_generation.integrate(replace, section)

# A details refresh reads many rows from one game file. Only its synchronous
# presentation helpers get a read-only snapshot. Keep editing and launching live.
from textwrap import indent
profiles = read('GameProfiles')
readers = profiles[profiles.index('    var hasSettings: Bool'):profiles.index('    /// Sets or (nil / "") removes')].rstrip()
replace('GameProfiles', readers, readers + '''

    struct Snapshot {
        let text: String
        let values: [String: String]

''' + indent(readers, '    ') + '''
    }

    var snapshot: Snapshot {
        let raw = text
        return Snapshot(text: raw, values: Self.parse(raw))
    }''')
page = 'BCDGamePageLive'
replace(page, 'let profile = GameProfile(windowsPath: path)\n        d.program = program(entry)',
        'let profile = GameProfile(windowsPath: path).snapshot\n        d.program = program(entry)')
for name in ('display', 'direct3D', 'controls'):
    signature = f'func {name}(_ entry: LibraryEntry, _ profile: GameProfile)'
    replace(page, signature, signature.replace('GameProfile', 'GameProfile.Snapshot'))
for unit, signature in (
    (page, 'func line(_ key: String, _ title: String, _ profile: GameProfile,'),
    ('BCDGameSetup/BCDGamePageLiveSetup', 'func setupGroups(_ game: BCDGame, _ entry: LibraryEntry, _ profile: GameProfile)'),
    ('BCDPresentFXLive', 'func controls(_ entry: LibraryEntry, _ file: GameProfile)'),
):
    replace(unit, signature, signature.replace('GameProfile', 'GameProfile.Snapshot'))
replace(page, 'compatibility(entry), controls(entry', 'compatibility(entry, profile), controls(entry')
replace(page, 'func compatibility(_ entry: LibraryEntry)',
        'func compatibility(_ entry: LibraryEntry, _ profile: GameProfile.Snapshot)')
replace(page, 'GameProfile(windowsPath: path).get("env.MADEIRA_JAPANESE")', 'profile.get("env.MADEIRA_JAPANESE")')

import launch_space
launch_space.integrate(read, replace)
import aspect_ratio
aspect_ratio.integrate(read, files, replace, section)
# The Dock profile call is expanded by aspect_ratio first.
replace('ContentView', '''        if let profile {
            BCDAspectRatioModsLive.followMonitor(profile)
            BCDLaunch.applyLibrary(profile, sessionLog: false)
        }''', '''        let dockTuned: Set<String>
        if let profile {
            BCDAspectRatioModsLive.followMonitor(profile)
            let layer = BCDLaunch.applyLibrary(profile, sessionLog: false)
            // The exported layer also contains the game's own file. Keep track
            // of which keys came only from auto-tune before merging the entry.
            let eaBrowser = !layer.isEmpty && DeckPartnerPlan.usesInstalledEABrowser(
                app: game.id, ea: DeckPartnerPlan.usesEA(options, app: game.id))
            dockTuned = eaBrowser
                ? Set(layer.keys).subtracting(AutoTune.userKeys(profile)) : []
        } else { dockTuned = [] }''')
# Steam must return the same set of games even when we already have
# localized titles. Otherwise refreshing can hide family playtime.
replace('SteamOwnedLibrary', '''        if localized {
            request.writeBool(fieldNumber:6,value:false)      // do not exclude unvetted apps in the owned set
            request.writeString(fieldNumber:7,value:BCDSteamNames.language)
            request.writeBool(fieldNumber:9,value:true)       // include licensed family titles
        }''', '''        request.writeBool(fieldNumber: 6, value: false)
        if localized { request.writeString(fieldNumber: 7, value: BCDSteamNames.language) }
        request.writeBool(fieldNumber: 9, value: true)         // include licensed family titles''')
replace('BCDJIT', 'GLaDiOS 在运行时实时转译 Windows 游戏，iOS 要求开启 JIT 才能转译。',
        '运行 Windows 游戏和使用内置 Mac 运行环境的游戏需要 JIT，点「开始游戏」时会自动尝试启用。')
# Older generation-1 plans could select the wrong depot. Their identity omits
# the selection algorithm, so rebuild updates and repairs on resume.
# The queue reuses the journal when the rebuilt plan has the same identity.
replace('BCDGOG/BCDGOG', '        if let stored, stored.version == build.id, let info = pending(id),',
        '''        if build.generation != 1 || kind == .install,
           let stored, stored.version == build.id, let info = pending(id),''')
import mac_games
mac_games.integrate(replace, read)
import touch_controls
touch_controls.integrate(read, files, replace, section)
menus.settings_details(read, replace)
menus.session_help(read, replace)
import game_files
game_files.integrate(replace)
# A local Play can change both globals and then fail before library.begin.
# Measure once, after the final suspension, even when Dock has no profile.
view = read('ContentView')
start = view.index('            // madeira-bcd exe-window-auto', view.index('    private func startPreparedDock('))
folder = view[start:view.index('            let launchOption = dockLaunch.index', start)]
replace('ContentView', folder, '')
export = '            let dockTuned = exportDockLayer()'
replace('ContentView', export, folder + export)
import branding
branding.integrate(read, files, replace)
game_files.integrate_config_edits(read, replace)
import auto_tune
auto_tune.integrate(replace, section, read)
import palette
palette.integrate(read, files, replace, section)
import cloud_saves
cloud_saves.integrate(read, files, replace, section)
import assetto
assetto.integrate(replace)
import bilingual
bilingual.integrate(read, files, replace, section)
emit()
bilingual.apply(out, pairs)
