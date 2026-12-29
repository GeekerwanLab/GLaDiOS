"""Settings display and override edits. Preserve the engine catalog and update keys verbatim."""
from pathlib import Path
import json,plistlib,re
ROOT=Path(__file__).resolve().parents[2]
LOCAL=ROOT/'Tools/Localization'

def install_fex_defaults(app):
    """Use Wine's own precedence and last-line handling, including CR and legacy text."""
    path = app / 'WineProcessBridge.m'
    source = path.read_text()
    start = '                NSString *text = nil;'
    loaded = '                    /* end madeira-bcd: bcd-cfg-bytes-v1 */'
    game = '                /* madeira-bcd: print every setting line of the game'
    anchor = '                /* madeira-bcd (upstream Madeira #567'
    if (any(source.count(token) != 1 for token in (start, loaded, game, anchor)) or
            not source.index(start) < source.index(loaded) < source.index(game) < source.index('[madeira-env] game') < source.index(anchor)):
        raise ValueError('Check Wine game settings before applying FEX defaults')
    source = source.replace(start, start + '\n                BOOL globalConfigReady = YES;')
    source = source.replace(loaded, loaded + '\n                    globalConfigReady = cfg != nil;')
    # setenv in the game loop may invalidate the earlier getenv pointer.
    ready = '                BOOL gameConfigReady = !gameCfg || !*gameCfg || gtext != nil;'
    source = source.replace(game, ready + '\n' + game)
    path.write_text(source.replace(anchor, '''                extern void gladios_request_fex_defaults(void);
                if (globalConfigReady && gameConfigReady &&
                    (text || ![[NSFileManager defaultManager] fileExistsAtPath:[docs stringByAppendingPathComponent:@MADEIRA_CFG_FILE]]))
                    gladios_request_fex_defaults();
''' + anchor))

def fex_profiles():
    """Read the app-owned literal tables without Swift generation or app startup I/O."""
    app = (ROOT / 'App/Integration/DeckFEXOptions.swift').read_text()
    names = re.findall(r'^\s*case (\w+) = "(GLADIOS_FEX_[A-Z0-9_]+)"$', app, re.M)
    rows = re.findall(r'^\s*\(\.(\w+), \.(both|arm64ec|wow64), \.(\w+), "', app, re.M)
    profiles = re.findall(r'^\s*"([a-z0-9-]+)": \("([01])", \.(\w+)\),?$', app, re.M)
    keys = dict(names)
    groups = {group for _, _, group in rows}
    if (not names or not profiles or len(keys) != len(names) or len(set(keys.values())) != len(names)
            or list(keys) != [key for key, _, _ in rows] or len(set(p for p, _, _ in profiles)) != len(profiles)
            or {group for _, _, group in profiles} != groups or 'common' not in groups):
        raise ValueError('Inconsistent GLaDiOS FEX option declarations')
    available = {}
    for profile, fallback, extra in profiles:
        targets = {keys[key]: target for key, target, group in rows if group in ('common', extra)}
        available[profile] = fallback, targets
    return {'env.' + key for key in keys.values()}, available


def compile_options(dist,catalog,preview=False):
    blob=json.loads((LOCAL/'ChoiceLabels.json').read_text())
    rows=blob['rows']=json.loads((LOCAL/'Options.zh-Hans.json').read_text())
    text=Path(catalog).read_text()
    keys=set(re.findall(r'ConfigOption\(key: "([^"]+)"',text))
    switches, _ = fex_profiles()
    if not keys.isdisjoint(switches):
        raise ValueError('Check GLaDiOS FEX option keys and catalog conflicts')
    keys.update(switches)
    categories=set(re.findall(r', category: "([^"]+)"',text))
    choices=set()
    for ln in text.splitlines():
        if 'choices: [' not in ln:continue
        value=ln.split('choices: [',1)[1].split('], sources:',1)[0]
        choices.update(json.loads(x)for x in re.findall(r'\("(?:\\.|[^"\\])*", ("(?:\\.|[^"\\])*")\)',value))
    assert keys and categories==set(blob['groups']) and choices==set(blob['labels'])
    assert len(set(blob['groups'].values()))==len(categories)
    assert all(len(v)>1 and (re.search('[一-龥]',v) or v=='Direct3D 12') for v in blob['groups'].values())
    if not preview and rows.keys()!=keys:
        raise ValueError(('Update the GLaDiOS settings catalog',len(keys-rows.keys()),len(rows.keys()-keys)))
    for key,(title,summary) in rows.items():
        assert title.strip() and len(title)<75 and len(summary)<180
        assert re.search('[一-龥]',title) and 'BCD' not in title+summary, key
    (dist/'DeckOptions.plist').write_bytes(plistlib.dumps(blob,fmt=plistlib.FMT_BINARY))
    print('Localized settings',len(rows),'of',len(keys),'keys,',len(categories),'groups,',len(choices),'distinct choices')

def integrate(read,files,replace,section,pairs):
    # Only the All Settings backend opts into the Wine view of these keys.
    # Keep the standalone reader buildable without any Deck types.
    files['MadeiraConfig'] = read('MadeiraConfig') + '\n' + (ROOT / 'Runtime/Launch/DeckFEXOverrides.swift').read_text()
    replace('MadeiraConfig', 'static func applyGame(_ text: String?) throws',
            'static func applyGame(_ text: String?, savedFEX: FEXOverrides? = nil, onFailure: () -> Void = {}) throws')
    replace('MadeiraConfig', '        let profileURL = bcdProfileURL()', '''        let profileURL = bcdProfileURL()
        if profileURL == nil, let path = getenv("MADEIRA_CFG_GAME"), path.pointee != 0 { onFailure() }''')
    replace('MadeiraConfig', 'guard let u = gameURL else { return [:] }',
            'guard let u = gameURL else { onFailure(); return [:] }')
    replace('MadeiraConfig', '            let profileText = (try? String(contentsOf: profileURL, encoding: .utf8)) ?? ""',
            r'''            let profileText: String
            var repaired = false
            do {
                let raw = try String(contentsOf: profileURL, encoding: .utf8)
                let updated = savedFEX?.repairing(raw)
                repaired = updated != nil
                profileText = updated ?? raw
            } catch { onFailure(); profileText = "" }''')
    replace('MadeiraConfig', 'if pairs.isEmpty || text == nil {',
            'if (pairs.isEmpty || text == nil) && !repaired {')
    replace('MadeiraConfig', 'if !profilePairs.isEmpty { setenv("MADEIRA_CFG_GAME",',
            'if !profilePairs.isEmpty || (savedFEX != nil && !profileText.isEmpty) { setenv("MADEIRA_CFG_GAME",')
    # Dock drops two layout settings during one-time installs. Preserve a
    # game override after a non-LF separator on the same physical line.
    replace('DockInstallers', r'''        var kept = text.components(separatedBy: "\n").filter { line in
            guard layout, installSessionDroppedKeys.contains(key(line)) else { return true }
            dropped.append(key(line))
            return false
        }''', r'''        var kept = text.components(separatedBy: "\n").compactMap { line -> String? in
            guard layout, installSessionDroppedKeys.contains(key(line)) else { return line }
            dropped.append(key(line))
            return MadeiraConfig.FEXOverrides(Data(line.utf8), keys: DeckFEXOptions.configurationKeys).launch
        }''')
    replace('MadeiraConfig', 'static func all() -> [String: String] {',
            'static func all(fexKeys: Set<String> = [], includeFEXAliases: Bool = false) -> [String: String] {')
    replace('MadeiraConfig', '        return parse(String(decoding: data, as: UTF8.self))',
            '''        var values = parse(String(decoding: data, as: UTF8.self))
        for key in fexKeys { values.removeValue(forKey: key) }
        for line in FEXOverrides(data, keys: fexKeys).settings where includeFEXAliases || fexKeys.contains(line.key) {
            values[line.key] = line.value
        }
        return values''')
    replace('MadeiraConfig', 'static func set(_ key: String, _ value: String?) -> Bool {',
            'static func set(_ key: String, _ value: String?, fexKeys: Set<String> = []) -> Bool {')
    replace('MadeiraConfig', '            data = d\n        }', r'''            data = d
        }
        do {
            if let edited = try FEXOverrides.edit(data, key: key, value: value, keys: fexKeys) {
                try edited.write(to: u, options: .atomic)
                return true
            }
        } catch { return false }''')
    game_lines = r'        var lines = text.components(separatedBy: "\n")'
    replace('GameProfiles', game_lines, r'''        let original = text
        do {
            let stored = value?.isEmpty == true ? nil : value
            if let edited = try MadeiraConfig.FEXOverrides.edit(Data(original.utf8), key: key, value: stored, game: true) {
                text = String(decoding: edited, as: UTF8.self)
                return
            }
        } catch { return }
        var lines = original.components(separatedBy: "\n")''')
    replace('MadeiraConfig', 'static func resetOverrides(keeping protected: Set<String>) throws -> Int {',
            'static func resetOverrides(keeping protected: Set<String>, fexKeys: Set<String> = []) throws -> Int {')
    replace('MadeiraConfig', '        let data: Data\n        do { data = try Data(contentsOf: url) }',
            '        var data: Data\n        do { data = try Data(contentsOf: url) }')
    replace('MadeiraConfig', '        var output = data.starts(with: bom) ? bom : Data()',
            '''        let selected = fexKeys.subtracting(protected)
        let overrides = FEXOverrides(data, keys: selected)
        var removed = Set(overrides.settings.map { $0.key }.filter { selected.contains($0) })
        if !removed.isEmpty { data = try overrides.removing(removed, from: data) }
        var output = data.starts(with: bom) ? bom : Data()''')
    replace('MadeiraConfig', '        var removed = Set<String>()\n', '')
    # Match parse and resetOverrides: keep the UTF-8 BOM outside the editable lines.
    replace("MadeiraConfig",'''        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> Data in
            line.last == 0x0D ? Data(line.dropLast()) : Data(line)
        }''','''        let bom = Data([0xef, 0xbb, 0xbf])
        var out = data.starts(with: bom) ? bom : Data()
        let body = data.dropFirst(out.count)
        var lines = body.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> Data in
            line.last == 0x0D ? line.dropLast() : line
        }''')
    replace("MadeiraConfig",'''        var out = Data(lines.joined(separator: [0x0A]))
        if !lines.isEmpty { out.append(0x0A) }''','''        out.reserveCapacity(data.count)
        for line in lines {
            out.append(line)
            out.append(0x0A)
        }''')

    # Both layout branches rebuild the detail. Keep only the current visit's
    # presentation choices across that change, never the editor drafts or guide.
    replace("BCDSettings", "    @Published var selected: BCDSettingsSection", '''    @Observable final class OptionFilter {
        var query = ""
        var fromDirectory = false
        var overridesOnly = false
        var technicalNotes = false
    }
    private(set) var optionFilter = OptionFilter()
    @Published var selected: BCDSettingsSection {
        didSet { if oldValue == .all && selected != .all { optionFilter = OptionFilter() } }
    }''')
    replace("BCDSettings", "    private func leave(_ section: BCDSettingsSection) {",
            '''    private func leave(_ section: BCDSettingsSection) {
        if mode == .stacked && selected == .all && (!retainsDetail || optionFilter.fromDirectory) {
            optionFilter = OptionFilter()
        }''')
    replace("BCDSettings", "        allQuery = query", '''        optionFilter = OptionFilter()
        allQuery = query''')
    replace("BCDSettings", "Self.allSettings(model.backends.allSettings)", "allSettings(model.backends.allSettings)")
    replace("BCDSettings", "    private static func allSettings(_ backend: some BCDAllSettingsBackend) -> AnyView { AnyView(BCDAllSettings(backend: backend)) }",
            '''    private func allSettings(_ backend: some BCDAllSettingsBackend) -> AnyView {
        // Reopening this section from a split sidebar replaces the filter.
        // Rebind controller actions even when their value tokens are unchanged.
        @Bindable var filter = model.optionFilter
        return AnyView(BCDAllSettings(backend: backend, query: $filter.query,
                                      overridesOnly: $filter.overridesOnly, technicalNotes: $filter.technicalNotes)
            .id(ObjectIdentifier(filter)))
    }''')
    unit="BCDSettingsAll"
    def edit(a,b):replace(unit,a,b)
    edit('    @State private var query = ""','''    @Binding var query: String
    @Binding var overridesOnly: Bool
    @Binding var technicalNotes: Bool
    @State private var acceptsInput = false
    @State private var guide = DeckOptionGuide()''')
    edit('        let shown = backend.entries.filter { matches($0) }','''        let term = DeckOptionGuide.searchKey(query.trimmingCharacters(in:.whitespacesAndNewlines))
        let shown = guide.entries(backend.entries, matching: term,
                                  overrides: overridesOnly ? backend.values : nil)''')
    edit('BCDSettingsText.matches(query, key: key, title: "", note: "", category: "")',
         'DeckOptionGuide.matchesCustomKey(key, query: query)')
    edit('            if !model.allQuery.isEmpty { query = model.allQuery }','''            acceptsInput = true
            if !model.allQuery.isEmpty { query = model.allQuery }
            #if IDECK_PREVIEW
            if let sample = UserDefaults.standard.string(forKey:"DeckOptionQuery") { query = sample }
            #endif''')
    # A user edit can leave the page before SwiftUI delivers onChange.
    edit('    private func searchField(count: Int)', '''    private func toggleNotes() {
        if acceptsInput { technicalNotes.toggle() }
    }

    private func setOverridesOnly(_ value: Bool) {
        if acceptsInput { overridesOnly = value }
    }

    private func editQuery(_ text: String) {
        guard acceptsInput else { return }
        let previous = query
        guard text != previous else { return }
        query = text
        if !previous.isEmpty && model.allQuery == previous { model.allQuery = "" }
    }

    private func searchField(count: Int)''')
    edit('TextField("Find an option", text: $query)', """let hint = "Find an option"
            TextField(hint, text: Binding(get: { query }, set: { editQuery($0) }), prompt: Text(verbatim: hint).foregroundStyle(BCDStyle.textSoft))""")
    edit('Button { query = "" }', 'Button { editQuery("") }')
    section(unit,'    private func matches(_ entry: BCDConfigEntry)','    private var unlistedKeys:', '')
    section(unit,'            Text("Every option BCD reads','                .font(BCDStyle.body', '''            Text("大部分选项在重开 GLaDiOS 后生效。选择默认值会移除对应配置，也可在手柄上按 Y 恢复。内存开关位于「内存与性能」。")
''')
    # A stored override may outlive its source build. Never display it
    # twice, or as a stray text box when returning to the template.
    edit('!backend.catalogKeys.contains(key)',
         '!backend.catalogKeys.contains(key) && !DeckFEXOptions.keys.contains(key)')
    edit('BCDEyebrow(text: title)','BCDEyebrow(text: guide.category(title))')
    # English technical notes range up to several thousand characters.
    # Offer full descriptions in the same control as the Chinese guide.
    edit('        .onChange(of: model.allQuery)', '        .environment(\\.deckFullOptionNotes, DeckLanguage.isChinese || technicalNotes)\n        .onDisappear { acceptsInput = false }\n        .onChange(of: model.allQuery)')
    edit('struct BCDConfigRow: View {', 'struct BCDConfigRow: View {\n    @Environment(\\.deckFullOptionNotes) private var fullNotes')
    edit('BCDConfigRow(entry: entry,','BCDConfigRow(entry: guide.display(entry,technical:technicalNotes),')
    edit('if !entry.defaultValue.isEmpty { Text(',
         'if !entry.defaultValue.isEmpty && !DeckFEXOptions.defaultKeys.contains(entry.key) { Text(')
    edit('            let standard = entry.defaultValue == "1" ? "Standard (on)"',
         '''            let conditional = DeckFEXOptions.defaultKeys.contains(entry.key)
            let standard = conditional ? deckText("默认尝试", "Try by default") : entry.defaultValue == "1" ? "Standard (on)"''')
    edit('BCDSettingsChoice(value: "1", label: "On")',
         'BCDSettingsChoice(value: "1", label: conditional ? deckText("请求开启", "Enable if supported") : "On")')
    edit('    private var current: String { value ?? "" }', '''    private var current: String { value ?? "" }
    private var explicitEmpty: Bool { value == "" && DeckFEXOptions.defaultKeys.contains(entry.key) }
    private var shownChoice: String {
        explicitEmpty ? deckText("已设空值（关闭）", "Empty value (off)") : choices.first { $0.value == current }?.label ?? current
    }''')
    edit('        let shown = list.first { $0.value == current }?.label ?? current', '        let shown = shownChoice')
    edit('if choice.value == current { Label(', 'if !explicitEmpty && choice.value == current { Label(')

    # Share successful All settings edits with the other pages in this window.
    live='BCDSettingsLive'
    make='    static func make() -> BCDSettingsBackends {'
    # Only the single-expression factory needs a return added.
    implicit=make+'\n        BCDSettingsBackends('
    if implicit in read(live):
        replace(live,implicit,make+'\n        return BCDSettingsBackends(')
    replace(live,make,make+'''
        let graphics = BCDGraphicsLive()
        let controls = BCDControlsLive()
        let allSettings = BCDAllSettingsLive()
        allSettings.didSave = { [weak graphics, weak controls] key, values in
            guard let key else {
                graphics?.applySettings(values)
                graphics?.refreshMaximumRate()
                controls?.applySettings(values)
                return
            }
            switch key {
            case BCDLiveKey.promote:
                graphics?.refreshMaximumRate()
            case BCDLiveKey.padMode, BCDLiveKey.padOutput, "env." + BCDLiveKey.xinput:
                controls?.applySettings(values)
            case BCDLiveKey.desktopSize, BCDLiveKey.frameCap, BCDLiveKey.metalFX, BCDLiveKey.presentFX,
                 BCDLiveKey.metal4Backend, DeckMetalBackend.envKey, BCDLiveKey.direct3D9, BCDLiveKey.orientation,
                 BCDPostFX.presetKey, BCDPostFX.lutKey, BCDPostFX.enableKey:
                graphics?.applySettings(values)
            default: break
            }
        }''')
    replace(live,'graphics: BCDGraphicsLive(), controls: BCDControlsLive(),','graphics: graphics, controls: controls,')
    replace(live,'allSettings: BCDAllSettingsLive(),','allSettings: allSettings,')
    replace(live,'    @Published private(set) var changed = false','''    @Published private(set) var changed = false
    fileprivate var didSave: ((String?, [String: String]) -> Void)?''')
    replace(live,'        values = MadeiraConfig.all()\n        changed = true','''        values = MadeiraConfig.all()
        if values[key] == stored { didSave?(key, values) }
        changed = true''')
    replace(live,'        if count > 0 {\n            changed = true','''        if count > 0 {
            didSave?(nil, values)
            changed = true''')

    # Keep the original flag fallback, and enumerate LUTs only on a full read.
    rate='holdMaximumRate = ProMotionIntent.holdMaximum'
    luts='        postFXLUTs = BCDPostFXLive.listLUTs()\n'
    replace(live,'        '+rate+'\n','')
    replace(live,luts,'')
    replace(live,'    private func read() {\n        let values = MadeiraConfig.all()\n','''    private func read() {
        applySettings(MadeiraConfig.all())
        refreshMaximumRate()
'''+luts+'''    }

    fileprivate func refreshMaximumRate() { '''+rate+''' }

    fileprivate func applySettings(_ values: [String: String]) {
''')
    cache='''    @Published private var values: [String: String] = MadeiraConfig.all()
    @Published private(set) var restartNeeded = false'''
    replace(live,cache,cache+'''

    fileprivate func applySettings(_ values: [String: String]) { self.values = values }''')

    # Keep actual matches above the fold while filtering, particularly on phones.
    # The global reset affects invisible rows too. Only present it in the full list.
    edit('        let unlisted = unlistedKeys','''        let unlisted = unlistedKeys
        let results = lines(shown)
        let filtering = overridesOnly || !term.isEmpty''')
    # Keep the same TextField mounted when typing or clearing the first character.
    edit('            Text("大部分选项', '''            if !filtering {
                Text("大部分选项''')
    edit('            searchField(count: shown.count)', '''            }
            HStack(spacing:10) {
                searchField(count: shown.count + (filtering ? unlisted.count : 0))
                if filtering {
                    Button { toggleNotes() } label: {
                        Image(systemName:"character.bubble")
                            .font(.system(size:20,weight:.medium))
                            .frame(width:46,height:46)
                            .foregroundStyle(technicalNotes ? BCDStyle.onAccent : BCDStyle.textSoft)
                            .background(technicalNotes ? BCDStyle.violet : BCDStyle.surface,in:Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("选项说明")
                    .accessibilityValue(technicalNotes ? deckText("技术原文", "Full") : deckText("简体中文", "Compact"))
                    .bcdSettingsControl(BCDSettingsID.control(.all, "guide"),cornerRadius:23) { toggleNotes() }
                }
            }
            if !filtering {
                BCDSettingsGroup {
                    BCDSettingsActionRow(id: BCDSettingsID.control(.all, "guide"),
                        title: "选项说明", detail: technicalNotes ? deckText("技术原文", "Full") : deckText("简体中文", "Compact"),
                        symbol: "character.bubble") { toggleNotes() }
                }
            }
            BCDSettingsGroup {
                BCDSettingsToggleRow(id: BCDSettingsID.control(.all, "overrides"),
                                     title: DeckOptionGuide.overridesTitle,
                                     isOn: overridesOnly) { setOverridesOnly($0) }
                    .accessibilityValue(Text(verbatim: DeckOptionGuide.overridesState(overridesOnly)))
            }
            if !filtering {''')
    # Keep the filter mounted while changing scope. Hide both whole-page
    # reset and the add form (including their controller actions) in this mode.
    edit('            addEntry', '            if !overridesOnly { addEntry }')
    edit('            if shown.isEmpty && unlisted.isEmpty {', '''            if shown.isEmpty && unlisted.isEmpty {
                if overridesOnly {
                    Text(verbatim: term.isEmpty ? DeckOptionGuide.overridesEmpty : DeckOptionGuide.overridesUnmatched)
                        .font(BCDStyle.body(15)).foregroundStyle(BCDStyle.textSoft)
                } else {''')
    edit('            if !unlisted.isEmpty {', '            }\n            if !unlisted.isEmpty {')
    edit('            if !query.isEmpty {', '            if overridesOnly || !query.isEmpty {')
    edit('                Button { editQuery("") }', '            }\n            if !query.isEmpty {\n                Button { editQuery("") }')
    edit('            if backend.changed', '            }\n            if backend.changed')
    edit('ForEach(lines(shown))','ForEach(results)')
    edit('order(shown, unlisted)','order(results, unlisted, filtering:filtering)')
    edit('let options = shown.filter { $0.category == category }','let options = grouped[category] ?? []')
    edit('        var out: [Line] = []','''        let grouped = Dictionary(grouping:shown,by: { $0.category })
        var out: [Line] = []
        out.reserveCapacity(shown.count + grouped.count)''')
    section(unit,'    private func order(_ shown:', '    // MARK: Search', '''    private func order(_ results:[Line], _ unlisted:[String], filtering:Bool) -> [String] {
        var ids = ["search", "guide", "overrides"].map { BCDSettingsID.control(.all, $0) }
        if !filtering { ids.append(BCDSettingsID.control(.all, "reset-defaults")) }
        for case .option(let entry, _, _) in results { ids.append(BCDConfigRow.focusID(entry.key)) }
        ids += unlisted.map(BCDConfigRow.focusID)
        if !overridesOnly {
            ids += ["new-key", "new-value", "add"].map { BCDSettingsID.control(.all, $0) }
        }
        return ids
    }

''')
    edit('Text(BCDSettingsText.scrub(entry.note))','Text(verbatim:entry.note).lineLimit(fullNotes ? nil : 5)')
    replace('BCDSettingsLive','var schedHints = BCDSchedHints.mode(MadeiraConfig.get(BCDSchedHints.key)).rawValue',
            'var schedHints = ""')
    replace('BCDSettingsLive','        var out: [BCDMemoryKey: String] = [:]','''        let config = MadeiraConfig.all()
        var out: [BCDMemoryKey: String] = [:]''')
    replace('BCDSettingsLive','Int(MadeiraConfig.get(name) ?? "")','Int(config[name] ?? "")')
    replace('BCDSettingsLive','''        backgroundGame = Self.minutes(MadeiraConfig.get(BCDLiveKey.backgroundRun))
        backgroundDownload = Self.minutes(MadeiraConfig.get(BCDLiveKey.backgroundDownload))
        backgroundSound = MadeiraConfig.get(BCDLiveKey.backgroundSound) == "1"
        backgroundCPU = BCDBackgroundCPU.rowValue(MadeiraConfig.get(BCDLiveKey.backgroundCPU))''',
            '''        backgroundGame = Self.minutes(config[BCDLiveKey.backgroundRun])
        backgroundDownload = Self.minutes(config[BCDLiveKey.backgroundDownload])
        backgroundSound = config[BCDLiveKey.backgroundSound] == "1"
        backgroundCPU = BCDBackgroundCPU.rowValue(config[BCDLiveKey.backgroundCPU])
        schedHints = BCDSchedHints.mode(config[BCDSchedHints.key]).rawValue''')
    replace('BCDSettingsLive','        MadeiraConfig.set(BCDSchedHints.key, value.isEmpty ? nil : value)',
            '        guard MadeiraConfig.set(BCDSchedHints.key, value.isEmpty ? nil : value) else { return }')
    for old,localized in {
        'Reset to Defaults':'恢复默认设置',
        'Restore all options on this page, including custom lines, Steam Cloud options and search results you have filtered out? Your games, saves, per-game settings and dedicated memory switches are kept.':'要重置此页的所有选项吗？自定义配置、Steam 云选项和未显示的搜索结果都将重置。游戏、存档、单独的游戏设置和专用内存开关会保留。',
        'Reset All Settings to Defaults?':'恢复此页所有选项的默认值？',
        'Restore Defaults':'恢复默认值','These settings already use their defaults.':'所有选项已是默认值。',
        'Default settings restored.':'已恢复默认设置。','BCD could not reset bcd.cfg. Check that the file is writable and try again.':'无法重置全局配置，请确认配置文件可写后重试。',
        'Find an option':'搜索选项或配置键','Clear the search':'清除搜索',
        'Other lines in bcd.cfg':'其他全局配置','Add a line':'添加配置',
        'For an option the list does not have, such as env.FEX_TSOENABLED = 1. A key as this list shows it works too.':'可输入未列出的环境变量或配置键，也可使用上方显示的简写。请先确认兼容层支持该选项。',
        'key, or env.NAME':'配置键或 env.NAME','value':'值','Add to bcd.cfg':'写入全局配置',
        r'standard \(BCDSettingsText.scrub(entry.defaultValue))':r'默认 \(BCDSettingsText.scrub(entry.defaultValue))',
        'set':'已设置','Standard (on)':'默认开启','Standard (off)':'默认关闭','Standard':'默认',
        'On':'开启','Off':'关闭',r'Yours: \(value)':r'自定义（\(value)）'
    }.items():
        token='"'+old+'"'
        pairs[unit+".swift",'"'+localized+'"']=token
        s=read(unit)
        if token not in s:raise ValueError(('Settings wording changed',token))
        files[unit]=s.replace(token,'"'+localized+'"')

    # A failed write must leave both the restart flag and the Add form untouched.
    replace(live, '''        guard stored != values[key] else { return }
        MadeiraConfig.set(key, stored)
        values = MadeiraConfig.all()''', '''        guard stored != values[key] else { return }
        guard MadeiraConfig.set(key, stored, fexKeys: DeckFEXOptions.configurationKeys) else { return }
        values = MadeiraConfig.all(fexKeys: DeckFEXOptions.configurationKeys)''')
    for prefix in ('@Published private(set) var values = ', 'func refresh() { values = '):
        replace(live, prefix + 'MadeiraConfig.all()', prefix + 'MadeiraConfig.all(fexKeys: DeckFEXOptions.configurationKeys)')
    replace(live, 'MadeiraConfig.resetOverrides(keeping: RuntimeMemorySyncSettings.featuredKeys)',
            'MadeiraConfig.resetOverrides(keeping: RuntimeMemorySyncSettings.featuredKeys, fexKeys: DeckFEXOptions.configurationKeys)')
