# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Build reversible presentation choices for the pinned Swift overlays.

Keep Swift expressions (including plurals) intact. Never translate interpolated
values or run substitutions over user data, files or identifiers at runtime.
"""
import json
from pathlib import Path
import re

import brand_copy

LOCAL = Path(__file__).resolve().parents[1] / 'Localization'
HAN = re.compile('[一-鿿，。：！？；、（）「」《》]')
FORMAT = re.compile(r'%(?:\d+\$)?[-+0-9.]*[lhz]*[@diufgxs]')


def validate_table(english, chinese):
    """Protect the shipped formatting contract, including bundled iOS prompts."""
    if not english or english.keys() != chinese.keys():
        raise ValueError("Incomplete English or Chinese resources")
    for key, en in english.items():
        zh = chinese[key]
        if not isinstance(en, str) or not isinstance(zh, str) or (key.strip() and not (en.strip() and zh.strip())):
            raise ValueError("Empty translation for " + key)
        if re.search("[一-鿿]", en):
            raise ValueError("Chinese text in English translation for " + key)
        if not FORMAT.findall(key) == FORMAT.findall(en) == FORMAT.findall(zh):
            raise ValueError("Unmatched format specifiers for " + key)


# These literals are input syntax, matchers, persisted preset data, diagnostics
# or bilingual search aliases. They must not change with the display language.
STABLE = {
    ('AutoTuneCore.swift', '无法初始化 SteamAPI'),
    ('BCDGamePage.swift', '默认'),
    ('BCDPresentFXLive.swift', '0123456789xX×.,，'),
    ('BCDPresentFXLive.swift', '，'),
    ('StikJITHelper.swift', '[ideck-space] 完整主池分段置于游戏上方，保留下方代码区'),
    ('SwiftSteam/Library/SteamAppInfo.swift', '影之刃零'),
    ('SwiftSteam/Library/SteamAppInfo.swift', '黑神话：悟空'),
    ('SwiftSteam/Library/SteamAppInfo.swift', '苍之彼方的四重奏'),
}


def integrate(read, files, replace, section):
    replace('MadeiraApp', '            application\n', '            application.modifier(DeckInterfaceLocale())\n')
    mark = '            DeckMark(decorative: false).frame(width: 84, height: 84)'
    replace('BCDSetupView', mark, '''            HStack(spacing: 16) {
                DeckMark(decorative: false).frame(width: 84, height: 84)
                Spacer(minLength: 0)
                DeckLanguagePicker().frame(maxWidth: 260)
            }''')
    section('MadeiraDock', '                return installLacksMemory\n                    ? "', '                    : nil',
            '''                return installLacksMemory
                    ? "此游戏所需的地址空间超过当前安装的上限。请重新签名并申请提高内存上限，然后在「安装自检」中核对授权。"
''')
    replace('ContentView', '"  Tip: Use GetMoreRam to add increased-memory-limit"',
            '"  提示：请在签名时申请提高内存上限，并在「安装自检」中核对授权。"')
    unit = 'BCDSettingsAppearance'
    replace(unit, 'case main = "主色", rail = "导航栏颜色"', '''case main, rail
        var label: String { self == .main ? "主色" : "导航栏颜色" }''')
    files[unit] = read(unit).replace('target.rawValue', 'target.label')

    # The original short hint bar breaks English words on narrow phones.
    replace('BCDFocus', """    let hint: BCDHint
    var body: some View {
        HStack(spacing: 7) {""", """    let hint: BCDHint
    var compact = false
    var body: some View {
        HStack(spacing: compact ? 4 : 7) {""")
    replace('BCDFocus', 'Text(hint.title).font(BCDStyle.label(14)).foregroundStyle(BCDStyle.text)',
            """Text(hint.title).font(BCDStyle.label(compact ? 12 : 14)).foregroundStyle(BCDStyle.text)
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.8)""")
    replace('BCDGamePage', """        HStack(spacing: 22) {
            if !leading { Spacer() }
            ForEach(hints) { BCDHintView(hint: $0) }
            if leading { Spacer() }
        }
        .frame(height: 40)""", """        DeckHintStrip(hints: hints, leading: leading).frame(height: 40)""")

    # Keep the English copy short enough for a small settings pane.
    for source, label in [
        ("BCD can use", "GLaDiOS 可用内存"),
        ("Measured now. Past this, iOS closes BCD and the game with it.", "当前实测值。超过此上限时，iOS 会关闭 GLaDiOS 和正在运行的游戏。"),
        ("Helper memory adds", "助手额外提供的内存"),
        ("Extended address space", "扩展地址空间"),
        ("The standard space of about 64 GB. A few large games need the extended-virtual-addressing entitlement.",
         "标准空间约为 64 GB。部分大型游戏需要扩展虚拟寻址权限。"),
        ("Memory in this device", "设备内存"),
    ]:
        replace("BCDSettingsSections", '"' + source + '"', '"' + label + '"')

    # Only presentation changes. Keep the Steam depot preference, existing
    # user titles, PICS aliases, game IDs and country selection independent.
    # Request service messages in the current UI language. The owned-games
    # name lookup still fetches Chinese aliases for bilingual search. Neither
    # request is allowed to change a game's language or its installed depots.
    replace('SwiftSteam/Core/SteamSession', 'logon.clientLanguage = "schinese"',
            'logon.clientLanguage = DeckLanguage.current.storeCode')
    steam = 'SwiftSteam/Library/SteamAppInfo'
    replace(steam, '    var simplifiedName: String?', '''    var simplifiedName: String?
    // Store only differences. Older library caches decode these as nil.
    struct EnglishListing: Codable, Hashable, Sendable {
        var name: String?
        var capsule: String?
        var hero: String?
        var header: String?
    }
    var englishListing: EnglishListing?''')
    replace(steam, "            // Artwork names, English first, else any language.",
            "            // Keep the legacy fallback and any explicitly supplied English artwork.")
    replace(steam, 'func asset(_ node: Any?) -> String?', 'func asset(_ node: Any?, englishOnly: Bool = false) -> String?')
    replace(steam, 'let order = ["schinese","english"] + languages.keys.sorted()',
            'let order = englishOnly ? ["english"] : ["schinese","english"] + languages.keys.sorted()')
    replace(steam, '            info.headerImage = asset(common["header_image"])', '''            info.headerImage = asset(common["header_image"])
            var english = EnglishListing()
            for key in ["name_localized", "localized_name"] {
                if let names = common[key] as? [String: Any],
                   let name = BCDSteamNames.clean(names["english"] as? String) {
                    if name != info.name { english.name = name }
                    break
                }
            }
            if let assets = common["library_assets_full"] as? [String: Any] {
                let capsule = assets["library_capsule"] as? [String: Any]
                let cover = asset(capsule?["image2x"], englishOnly: true) ?? asset(capsule?["image"], englishOnly: true)
                let hero = asset((assets["library_hero"] as? [String: Any])?["image"], englishOnly: true)
                if cover != info.libraryCapsule { english.capsule = cover }
                if hero != info.libraryHero { english.hero = hero }
            }
            let header = asset(common["header_image"], englishOnly: true)
            if header != info.headerImage { english.header = header }
            if english != EnglishListing() { info.englishListing = english }''')
    replace('SteamOwnedLibrary', '    var catalogName: String { BCDSteamNames.title(id,name,simplifiedName) }',
            '''    var englishListing: SteamAppInfo.EnglishListing?
    var catalogName: String {
        if !DeckLanguage.isChinese, let title = englishListing?.name { return title }
        return BCDSteamNames.title(id, name, simplifiedName)
    }
    var catalogCapsule: String? { DeckLanguage.isChinese ? libraryCapsule : englishListing?.capsule ?? libraryCapsule }
    var catalogHero: String? { DeckLanguage.isChinese ? libraryHero : englishListing?.hero ?? libraryHero }
    var catalogHeader: String? { DeckLanguage.isChinese ? headerImage : englishListing?.header ?? headerImage }''')
    replace('SteamOwnedLibrary', '        simplifiedName = info.simplifiedName',
            '        simplifiedName = info.simplifiedName\n        englishListing = info.englishListing')
    replace('SteamGames', 'owned(id)?.libraryCapsule', 'owned(id)?.catalogCapsule')
    replace('SteamGames', 'owned(appID)?.headerImage', 'owned(appID)?.catalogHeader')
    replace('BCDLiveStore', 'asset(owned?.headerImage)', 'asset(owned?.catalogHeader)')
    replace('BCDLiveStore', 'asset(owned?.libraryHero)', 'asset(owned?.catalogHero)')
    replace('SwiftSteam/Library/SteamAppInfo', '        if let preferred, !preferred.isEmpty {return preferred}', '''        if !DeckLanguage.isChinese {
            if let pair = offline[id], original == pair.0 { return pair.1 }
            return original
        }
        if let preferred, !preferred.isEmpty {return preferred}''')
    replace('BCDLiveStore', '    private func rebuild() {', '''    func interfaceLanguageChanged() {
        art.removeAll(keepingCapacity: true)
        rebuild()
    }

    private func rebuild() {''')
    replace('BCDLiveFrontEnd', '            .onChange(of: scenePhase)', '''            .onChange(of: DeckLanguage.current) { _, _ in live.interfaceLanguageChanged() }
            .onChange(of: scenePhase)''')
    replace('BCDLiveStore', 'installed: installed?.name, alternate: alternate)',
            'installed: installed?.name, alternate: alternate) + [item.owned?.simplifiedName, item.owned?.englishListing?.name].compactMap { $0 }')
    replace('Library', 'g.id,raw:g.name,installed:nil)', 'g.id,raw:g.name,installed:nil,alternate:g.simplifiedName)')
    section('Library', '        let chinese=try await search(query,language:', '    static func search(_ text:String,language:', '''        let language: DeckLanguage = BCDSteamNames.hasHan(query) ? .chinese : DeckLanguage.current
        let matches = try await search(query,language:language.storeCode,country:country)
        if !matches.isEmpty || language == .english || BCDSteamNames.hasHan(query) { return matches }
        try Task.checkCancellation()
        return try await search(query,language:"english",country:country)
    }
''')
    replace('Library', 'request.setValue("zh-CN,zh;q=0.9,en;q=0.5",forHTTPHeaderField:"Accept-Language")',
            'request.setValue((language == "schinese" ? DeckLanguage.chinese : .english).acceptLanguage,forHTTPHeaderField:"Accept-Language")')
    replace('BCDAchievements/BCDAchievementLive', 'language: "schinese"', 'language: DeckLanguage.current.storeCode')


def template_literal(template, arguments):
    parts = template.split('{}')
    if len(parts) != len(arguments) + 1:
        raise ValueError('Changed interpolation count: ' + template)
    # Quote only the template fragments. SwiftSyntax supplies each entire
    # interpolation, including its original source spelling and delimiters.
    return '"' + ''.join(json.dumps(part, ensure_ascii=False)[1:-1] + argument
                          for part, argument in zip(parts, [*arguments, ''])) + '"'


def stored_type(binding):
    if binding.get('type'):
        return binding['type']
    if binding['name'] in ('reconfigureQuestion', 'reinstallQuestion'):
        return '(title: String, message: String)'
    if binding['name'] == 'choices':
        return '[(String, String)]'
    return 'String'


def rewrite(source, rows, pairs, english):
    edits = {}
    properties = {}
    occupied = 0
    file = rows[0]['file']
    for row in rows:
        start, literal = row['offset'], row['literal']
        end = start + row['length']
        if start < occupied:
            continue  # A complete outer literal owns its nested expressions.
        if source[start:end] != literal.encode():
            raise ValueError('Unexpected Swift source boundary: ' + file)
        key = '{}'.join(row['parts'])
        binding = row.get('stored')
        if (row['call'] == 'deckText' or (file == 'BCDThemeCore.swift' and row['label'] == 'name')
                or ((file, key) in STABLE and (file != 'BCDGamePage.swift' or row['call'] == 'contains'))):
            continue
        original = pairs.get((file, literal))
        if original is None or 'GetMoreRam' in original or 'paid developer account' in original:
            if key not in english:
                raise ValueError(f"Missing English copy in {file}:{row['line']}: {key}")
            arguments = list(row['arguments'])
            # Interpolations can include small default labels or separators.
            for nested in rows:
                if start < nested['offset'] < end:
                    value = nested['literal']
                    other = pairs.get((file, value))
                    if other is None:
                        other = template_literal(english['{}'.join(nested['parts'])], nested['arguments'])
                    arguments = [arg.replace(value, other) for arg in arguments]
            original = template_literal(english[key], arguments)
        if file in ("BCDSetupView.swift", "BCDExplain.swift", "JITSetup.swift", "BCDJIT.swift"):
            original = (original.replace("Settings › JIT", "Settings › JIT & VPN")
                        .replace("Settings › Steam", "Settings › Stores & Accounts")
                        .replace("Settings › JIT & VPN & VPN", "Settings › JIT & VPN"))
        # These English sentences are recovered from the engine sources.
        # Keep their translation keys intact and update only navigation copy.
        if file in ("BCDSetupView.swift", "BCDReadinessCore.swift", "AutoTune.swift"):
            original = (original.replace("Settings › .NET Framework", "Settings › More › .NET Runtime")
                        .replace(r"Settings \u{203A} .NET Framework", "Settings › More › .NET Runtime")
                        .replace("Settings › Visual C++ runtime", "Settings › More › Visual C++"))
        if file in ("BCDSetupView.swift", "SteamRuntime.swift"):
            for separator in (" › ", " > "):
                original = original.replace("Settings" + separator + "BCD Dock", "Settings › More › Steam Client")
        if file == "MemoryRights.swift":
            original = original.replace("Settings › Logs", "Settings › Support › Logs & Diagnostics")
        elif file == "SwiftSteam/Core/SteamError.swift":
            original = original.replace("Enter it in the game's Options › Version, or pick another version.",
                                        "Search for Version in Game Options to enter the code or choose a different version.")
        elif file == "BCDAspectRatioMods.swift":
            original = original.replace("Options › Components", "Game Options › Settings › Compatibility & Tuning › Windows › Components")
        elif file == "BCDGameDLC.swift":
            original = original.replace("Options › DLC", "Game Options › Manage › Library & Versions › DLC")
        elif file == "AutoTune.swift":
            original = original.replace("on the game's page, under Auto-tune", "under Game Options › Settings › Compatibility & Tuning › Auto-Tune")
        elif file == "BCDVTInterp.swift":
            original = original.replace("Settings (Graphics, Experimental)", "Settings › Graphics & Display › Compatibility & Experiments")
        elif file == "BCDLossless.swift":
            original = (original.replace("Settings, under Graphics", "Settings › Graphics & Display › Lossless Scaling")
                        .replace("Settings under Graphics", "Settings › Graphics & Display › Lossless Scaling"))
        if HAN.search(original):
            raise ValueError('Untranslated English expression in ' + file + ': ' + original)
        if file == 'ConfigCatalog.generated.swift':
            # DeckOptionGuide uses these original labels as dictionary keys.
            updated = original
        else:
            # Preserve the contextual type at LocalizedStringKey call sites.
            updated = f'(DeckLanguage.isChinese ? {literal} : {original})'
            if binding:
                properties[binding['offset']] = binding
        edits[start] = (end, updated.encode())
        occupied = end
    # Static localized values must refresh without rebuilding any view or
    # model. Change just the enclosing declarations, including multi-line ones.
    for start, binding in properties.items():
        header = f"var {binding['name']}: {stored_type(binding)} {{ "
        edits[start] = (binding['value'], header.encode())
        end = binding['end']
        edits[end] = (end, b' }')
    limit = len(source)
    for left, (right, replacement) in sorted(edits.items(), reverse=True):
        if right > limit:
            raise ValueError('Overlapping UI edits in ' + file)
        source = source[:left] + replacement + source[right:]
        limit = left
    return source


def apply(folder, pairs):
    english = json.loads((LOCAL / 'English.json').read_text())
    # Here 关闭 dismisses a page. Other components use it for an off state.
    pairs['BCDSettings.swift', '"关闭"'] = '"Close"'
    count = 0
    for rows in brand_copy.scan(folder, '--interface'):
        path = folder / rows[0]['file']
        if not path.resolve().is_relative_to(folder.resolve()) or path.is_symlink():
            raise ValueError('Invalid source path')
        source = path.read_bytes()
        result = rewrite(source, rows, pairs, english)
        if result != source:
            path.write_bytes(result)
            count += 1
    print('Bilingual Swift overlays', count)
