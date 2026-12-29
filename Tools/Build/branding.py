"""Stage the GLaDiOS identity while preserving lookup keys, signatures and routes."""
from collections import Counter
import app_version
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

# Home Screen, Settings and notifications resolve the host application's
# primary icon. Import the compiler's plist alongside the compiled assets.
ICON_FILES = ("AppIcon60x60@2x.png", "AppIcon76x76@2x~ipad.png")
ICON_ROLES = {
    "CFBundleIcons": ("AppIcon60x60",),
    "CFBundleIcons~ipad": ("AppIcon60x60", "AppIcon76x76"),
}


def primary_icons(info):
    declarations = {k: v for k, v in info.items() if k.startswith("CFBundleIcon")}
    expected = {key: {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon",
                                             "CFBundleIconFiles": list(names)}}
                for key, names in ICON_ROLES.items()}
    if declarations != expected:
        raise ValueError("Unexpected primary icon declarations for iPhone or iPad")
    return declarations


def stage_icons(app, info, assets):
    """Replace template declarations, including any device-specific overrides."""
    fields = primary_icons(read(assets / "icons.plist"))
    files = ("Assets.car", *ICON_FILES)
    for name in files:
        src, dst = assets / name, app / name
        if (not src.is_file() or not src.stat().st_size or src.is_symlink() or dst.is_symlink()
                or (dst.exists() and not dst.is_file())):
            raise ValueError("Invalid compiled app icon resource: " + name)
    for name in files:
        shutil.copyfile(assets / name, app / name)
    for key in list(info):
        if key.startswith("CFBundleIcon"):
            del info[key]
    info.update(fields)


def check_catalog(entries):
    """AppIcon is also the original upstream name. Verify its actual layers."""
    marks = [v for v in entries if v.get('Name') == 'GLaDiOSMark']
    if (len(marks) != 1 or marks[0].get('PixelWidth') != 256 or marks[0].get('PixelHeight') != 256
            or any(re.search(r'(?i)(?:bcd|ideck)(?:logo|mark|icon)', str(v)) for v in entries)):
        return False
    icons = [v for v in entries if v.get('AssetType') == 'Icon Image']
    expected = {(d, a) for d in ('phone', 'pad') for a in (None, 'UIAppearanceDark', 'ISAppearanceTintable')}
    variants = {(v.get('Idiom'), v.get('Appearance')) for v in icons
                if v.get('Name') == 'AppIcon' and v.get('PixelWidth') == v.get('PixelHeight') == 1024}
    if len(icons) != len(expected) or variants != expected:
        return False
    stacks = [v for v in entries if v.get('AssetType') == 'IconImageStack']
    appearances = {'UIAppearanceLight', 'UIAppearanceDark', 'ISAppearanceTintable'}
    if len(stacks) != len(appearances) or {s.get('Appearance') for s in stacks} != appearances:
        return False
    for stack in stacks:
        layers = {layer.get('Name') for layer in stack.get('Layers', []) if layer.get('AssetType') == 'IconGroup'}
        if stack.get('Name') != 'AppIcon' or layers != {'AppIcon/Amber eye', 'AppIcon/GLaDiOS'}:
            return False
    return True


def check_assets(info, files, get):
    """Check declarations, the final Assets.car and both packaged fallback PNGs."""
    root_dir = Path(__file__).resolve().parents[2]
    primary_icons(info)
    required = ('Assets.car', *ICON_FILES)
    if (any(files.count(f) != 1 for f in required)
            or any(re.fullmatch(r'(?i)AppIcon[^/]*\.png', f) and f not in ICON_FILES for f in files)):
        return False
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        for file in required:
            (root / file).write_bytes(get(file))
        entries = json.loads(subprocess.check_output(['xcrun', 'assetutil', '--info', root / 'Assets.car']))
        return check_catalog(entries) and subprocess.run([
            'xcrun', 'swift', root_dir / 'Tools/Localization/CheckMark.swift', '--system-icons',
            root_dir / 'Docs/gladios.png', *(root / f for f in ICON_FILES)
        ]).returncode == 0


def integrate(read, files, replace):
    """Use one product heading for every path through the setup wizard."""
    wizard = "BCDSetupView"
    setup, count = re.subn(r'^(\s*)header\(("[^\n"]+"), symbol: "[^"]+"\)$',
                           r'\1DeckSetupHeading(title: \2)', read(wizard), flags=re.MULTILINE)
    if count != 10 or 'header(' in setup:
        raise ValueError("Review all onboarding and JIT headings")
    files[wizard] = setup
    # Reset only the scroll view on a new step or method. Refreshes within a page keep their place.
    stack_end = "            }\n            .foregroundStyle(BCDStyle.text)"
    replace(wizard, stack_end, "                .id(model.step).id(jitPath)\n" + stack_end)
    replace(wizard, r'用 GLaDiOS 在此 \(device) 上畅玩 Windows 游戏。',
            r'用 GLaDiOS 在此 \(device) 上运行 Windows 游戏和支持的 Mac 游戏。')
    replace(wizard, r'GLaDiOS 会在 Windows 游戏运行时实时转译 x86 代码，iOS 要求启用 JIT 才能转译。请选择此 \(device) 启用 JIT 的方式。',
            r'运行 Windows 游戏和使用内置 Mac 运行环境的游戏需要 JIT。请选择此 \(device) 开启 JIT 的方式。')

    # The welcome checklist still needs room for the language menu and
    # the two fixed actions on a 375-point phone.
    for original, short in (
        ('下面将介绍各项设置。每一步都可以跳过，稍后可随时回来设置。', '每一步都可以跳过，稍后可在「设置」中继续。'),
        ('选择此设备启用 JIT 的方式', '选择开启 JIT 的方式'),
        ('获取 GLaDiOS Dock 所需的 Steam 客户端文件', '为 GLaDiOS Dock 获取 Steam 文件'),
        ('为 .NET 游戏添加 Wine Mono', '为 .NET 游戏安装 Wine Mono'),
        ('获取大多数游戏所需的微软 Visual C++ 运行库', '获取微软 Visual C++ 运行库'),
    ):
        replace(wizard, '"' + original + '"', '"' + short + '"')

    # Settings, Quick Access and the recovery sheet opened from Play use a
    # different page. Keep its action, focus identifiers and dismissal intact.
    replace("BCDSectionKit", '        let title: String\n        var subtitle: String? = nil\n        var showsTitle = true',
            '        let title: String\n        var subtitle: String? = nil\n        var productHeading = false\n        var showsTitle = true')
    replace("BCDSectionKit", '                    Text(title).bcdFont(.title, 28).accessibilityAddTraits(.isHeader)',
            '''                    if productHeading {
                        DeckSetupHeading(title: title, compact: true)
                    } else {
                        Text(title).bcdFont(.title, 28).accessibilityAddTraits(.isHeader)
                    }''')
    replace("BCDJIT", 'showsTitle: showsTitle, scrolls: scrolls, focusPrefix: Self.prefix)',
            'productHeading: true, showsTitle: showsTitle, scrolls: scrolls, focusPrefix: Self.prefix)')
    replace("BCDJITLive", 'BCDJITLiveSection(enableJIT: enableJIT, back: { dismiss() })\n            .overlay(alignment: .topTrailing)',
            'BCDJITLiveSection(enableJIT: enableJIT, back: { dismiss() })\n            .safeAreaInset(edge: .top, alignment: .trailing, spacing: 0)')
    replace("BCDJITLive", 'ActionButton(title: "Done", kind: .outline, id: "settings.jit.done")',
            'ActionButton(title: "完成", kind: .outline, id: "settings.jit.done")')

    # The original storage keys and the JSON format are shared with previous
    # installs. Only the filenames created by Share need the product name.
    replace("SavesAndShortcuts", '"BCD-saves-', '"GLaDiOS-saves-')
    replace("BCDControlShareCore", 'static let fileSuffix = ".bcd-controls.json"',
            'static let fileSuffix = ".gladios-controls.json"')
    replace("BCDSettingsLive", 'appendingPathComponent("BCD logs",', 'appendingPathComponent("GLaDiOS logs",')
    replace("JITNetwork", "couldn't write BCD-Loopback.conf", "couldn't write GLaDiOS-Loopback.conf")
    replace("BCDFrontEnd", 'Label("BCD", systemImage: "gamecontroller.fill")',
            'Label { Text(verbatim: "GLaDiOS") } icon: { DeckMark().frame(width: 30, height: 30) }')
    # This unrelated lazy image loader renders *game* artwork. Avoid
    # confusing its private symbols with a copy of the former app logo.
    replace("BCDComponents", "private struct BCDLogoImage<", "private struct DeckGameArtworkImage<")
    replace("BCDComponents", "BCDLogoImage(urls:", "DeckGameArtworkImage(urls:")
    # Preserve the mixed-case wordmark in account and developer headings.
    replace("BCDComponents", "Text(text.uppercased())",
            'Text(text.contains("GLaDiOS") ? text : text.uppercased())')
    replace("ContentView", '.navigationTitle("BCD")', '.navigationTitle("GLaDiOS")')
    replace("BCDInputActions", 'add("BCD", ["menu", "keyboard", "keybar"])',
            'add("GLaDiOS", ["menu", "keyboard", "keybar"])')
    replace("BCDInputActions", 'case .menu: return "BCD menu"', 'case .menu: return "GLaDiOS 菜单"')
    replace("BCDSettingsCore", 'static func key(_ key: String) -> String { scrub(key) }',
            '''static func key(_ key: String) -> String {
        // Keep the real configuration key for writes and user-defined entries.
        let prefix = "env.BCD_"
        if key.hasPrefix(prefix), ConfigCatalog.keys.contains(key) {
            let short = "env." + key.dropFirst(prefix.count)
            if !ConfigCatalog.keys.contains(short) { return short }
        }
        return simpleEnvironmentKey(key) ?? scrub(key)
    }

    // The first search indexes every visible key. Skip the general text
    // replacements only when removing this prefix leaves no other old name.
    static func simpleEnvironmentKey(_ key: String) -> String? {
        let prefix = "env.MADEIRA_"
        guard key.hasPrefix(prefix) else { return nil }
        let suffix = key.dropFirst(prefix.count)
        guard !suffix.isEmpty, suffix.unicodeScalars.allSatisfy({ $0.isASCII }),
              !suffix.lowercased().contains("madeira") else { return nil }
        return "env." + suffix
    }''')
    # New wallpaper exports use the product name. Existing profiles still
    # read their saved paths and old bitmaps are not renamed or deleted.
    for unit in ("BCDGameSetup/BCDGamePageLiveSetup", "BCDGameSetupPage"):
        files[unit] = read(unit).replace("bcd-wallpaper.bmp", "GLaDiOS-wallpaper.bmp")
    replace("StikJITHelper", "Waiting for StikDebug to hand over JIT memory. The screen can freeze for up to 30 seconds. Don't close BCD.",
            "正在等待 StikDebug 准备 JIT 内存。画面可能会暂停最多 30 秒，请保持 GLaDiOS 打开。")

    # The same catalog can arrive in a signed update or survive in a cache.
    # Only its comments and rendered notes are copy. Never edit actual
    # settings, their clipboard payload, or the signed data itself.
    replace("BCDRecommendedCatalogView", "let shown = BCDSettingsText.scrub(line.text)",
            "let shown = BCDSettingsText.scrub(line.isComment ? DeckProductText.guidance(line.text) : line.text)")
    replace("BCDRecommendedCatalogView", r'BCDSettingsText.scrub(rule.notes.joined(separator: "\n\n"))',
            r'BCDSettingsText.scrub(DeckProductText.guidance(rule.notes.joined(separator: "\n\n")))')
    replace("AutoTuneCore", "return known.flatMap(Self.deckRuleReason) ?? knownReason",
            '''return known.flatMap(Self.deckRuleReason) ?? deckCachedCopy(knownReason)
    }

    // Load this index only for old, unbranded cached messages. A person's
    // own auto-tune rule can also contain the old name, even under a known ID.
    private static let originalMessages: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for rule in AutoTuneRules.load(builtIn: AutoTuneBuiltInRules.json, override: nil) {
            result[rule.id, default: []].insert(rule.reason)
            if let lead = rule.lead { result[rule.id, default: []].insert(lead) }
        }
        return result
    }()
    func deckCachedCopy(_ value: String?) -> String? {
        guard let value, let known else { return value }
        let updated = DeckProductText.guidance(value)
        guard value != updated, Self.originalMessages[known]?.contains(updated) == true else { return value }
        return updated''')
    replace("AutoTuneCore", "deckKnownLead ?? knownLeadText ??", "deckKnownLead ?? deckCachedCopy(knownLeadText) ??")
    replace("AutoTune", "if let lead = state.knownLeadText, let first",
            "if let lead = state.deckCachedCopy(state.knownLeadText), let first")


HELPERS = {"MadeiraJITHelper": "GLaDiOS JIT 助手", "MadeiraMemoryHost": "GLaDiOS 内存助手"}
JIT_MESSAGES = {
    "StikJIT reported a preparation state BCD doesn't recognize.": "StikJIT 返回的准备状态无法识别，请重新检查配置。",
    "The request is missing the target process or BCD's JIT script.": "缺少目标进程或 GLaDiOS 的 JIT 脚本。",
    "BCD detached cleanly from its built-in JIT helper.": "GLaDiOS 已与内置 JIT 助手正常断开。",
    "The JIT helper didn't get a request from BCD.": "JIT 助手没有收到 GLaDiOS 的请求。",
    "WireGuard relay is missing its control port.": "WireGuard 环回连接缺少控制端口。",
    "The JIT helper couldn't bind the WireGuard loopback port.": "JIT 助手无法使用 WireGuard 环回端口，请检查端口占用。",
    "WireGuard relay couldn't open its control socket.": "无法建立 WireGuard 环回控制连接。",
    "WireGuard relay stopped before the app connected.": "应用连接前，WireGuard 环回转发已停止。",
    "WireGuard loopback relay finished.": "WireGuard 环回转发已结束。",
    "The cached Developer Disk Image was cleared.": "已清除缓存的开发者磁盘映像。",
    "No pairing file came with the request.": "请求中缺少配对文件。",
    "All set: this device answers through the local connection, and the Developer Disk Image is ready.":
        "本机连接正常，开发者磁盘映像已就绪。",
}


def configure_host(info):
    """Apply the same scene settings to the Xcode target and the packaged template."""
    # A continuously resizable iPad scene rejects BCDOrientation's request
    # for a specific landscape side during play (UISceneError 101).
    info['UIRequiresFullScreen~ipad'] = True
    info['CFBundleDisplayName'] = info['CFBundleName'] = 'GLaDiOS'
    for entry in info.get('CFBundleURLTypes', []):
        if entry.get('CFBundleURLName') == 'iDeck JIT return':
            entry['CFBundleURLName'] = 'GLaDiOS JIT return'
    scenes = info.get('UIApplicationSceneManifest', {}).get('UISceneConfigurations', {})
    for group in scenes.values():
        for scene in group:
            if scene.get('UISceneConfigurationName') == 'BCD TV':
                scene['UISceneConfigurationName'] = 'GLaDiOS TV'


def prepare_targets(folder):
    """Brand Xcode's temporary targets too. Never change an ID or executable."""
    for name in ('Madeira', *HELPERS):
        path = folder / name / 'Info.plist'
        info = read(path)
        if name == 'Madeira':
            configure_host(info)
            app_version.stamp(info)
            for key in info:
                if key.endswith('UsageDescription'):
                    info[key] = brand(info[key])
        else:
            info['CFBundleDisplayName'] = info['CFBundleName'] = HELPERS[name]
        path.write_bytes(plistlib.dumps(info, sort_keys=False))

    helper = folder / 'MadeiraJITHelper/MadeiraJITHelper.swift'
    source = helper.read_text()
    for old, new in JIT_MESSAGES.items():
        if source.count('"' + old + '"') != 1:
            raise ValueError('Review JIT helper wording: ' + old)
        source = source.replace('"' + old + '"', '"' + new + '"')
    helper.write_text('// Modified for GLaDiOS: localized user-facing responses.\n' + source)
    # Responses are sent by a separate extension. Keep the existing payload
    # and translate only the helper's own fixed strings at the receiving end.
    host = folder / 'Madeira/JITBuiltInHost.swift'
    text = host.read_text()
    boundary = '        end(.success(response))'
    if text.count(boundary) != 1:
        raise ValueError('Review JIT helper response decoding')
    labels = json.dumps({zh: brand(en, False) for en, zh in JIT_MESSAGES.items()}, ensure_ascii=False, indent=12)
    localized = """        if !DeckLanguage.isChinese {
            let labels: [String:String] = [""" + labels[1:-1] + """        ]
            if let message = labels[response.message] {
                end(.success(.init(success: response.success, message: message, txmPresent: response.txmPresent)))
                return
            }
        }
"""
    host.write_text(text.replace(boundary, localized + boundary))
    update_theme(folder / 'Madeira')
    report = folder / 'Madeira/MemoryHostTest.m'
    previous = report.read_text()
    updated, count = re.subn(r'(\[NSString stringWithFormat:@"[^"\n]*)\bBCD (?=%\+lld MB|pid %d)',
                             r'\1GLaDiOS ', previous)
    if count != 4:
        raise ValueError("Unexpected memory report labels")
    report.write_text('// Modified for GLaDiOS: memory test labels.\n' + updated)


def update_theme(folder):
    # Only the built-in name is exported. The stable ID keeps the user's
    # palette and custom copies independent of the change.
    path = folder / 'BCDThemes.json'
    if not path.is_file():
        return
    presets = json.loads(path.read_bytes())
    for preset in presets:
        if preset.get('id') == 'bcd-violet' and preset.get('name') == 'BCD Violet':
            preset['name'] = '经典紫'
            path.write_text(json.dumps(presets, indent=2, ensure_ascii=False) + '\n')
            break

OLD=re.compile(r'(?<![A-Za-z0-9_./\\-])BCD(?![A-Za-z0-9_-])')
UPSTREAM=('LICENSE-BCD.md','github.com/thebcd69/bcd-games','BCD_POOL_BSS_MB')
PRESERVE=('BCD 附加条款',
          'BCD 与 Madeira 基于','BCD and Madeira are built on',"BCD's additional terms",
          'BCD Feedback','BCD FEEDBACK','LICENSE-BCD.md','BCD 项目上游','上游 BCD 版本',
          '上游项目 BCD Games','上游 BCD 的','上游项目 BCD 的','BCD Games by')
def brand(value, zh=True):
    value = value.replace('iDeck', 'GLaDiOS').replace('bcd-wallpaper.bmp', 'GLaDiOS-wallpaper.bmp')
    if zh:
        value = value.replace("bcd.cfg", "全局配置文件")
    if 'BCD' not in value: return value
    value=(value.replace('向 BCD 反馈这款游戏','向上游项目反馈这款游戏')
          .replace('BCD 反馈团队', '上游项目的反馈团队')
          .replace('BCD JIT 快捷指令','JIT 快捷指令')
          .replace('BCD 会向 GitHub 查询最新版本','GLaDiOS 会在 GitHub 查询上游项目的版本')
          .replace('由 BCD 设置：','由 GLaDiOS 设置，')
          .replace('BCD 与 Madeira 基于','GLaDiOS 沿用了上游项目的兼容层。这些项目基于')
          .replace('BCD 自有文件适用附加条款','上游项目的自有文件适用附加条款')
          .replace('源代码见 github.com/thebcd69/bcd-games','上游源代码见 github.com/thebcd69/bcd-games')
          .replace('BCD 及其依赖项目随应用提供的许可协议原文。','GLaDiOS、上游项目 BCD Games 及其依赖项的许可协议原文。'))
    keep={}
    def protect(m):
        token=f'\ue031{len(keep)}\ue032'
        keep[token]=m.group()
        return token
    value=re.sub('|'.join(re.escape(word)for word in PRESERVE),protect,value)
    value=OLD.sub('GLaDiOS',value)
    for marker,term in keep.items():value=value.replace(marker,term)
    return value

def remaining(value):
    for term in PRESERVE:value=value.replace(term,'')
    return OLD.findall(value) + re.findall('iDeck', value)


def lookup_aliases(display):
    """Old keys are needed for cached entries and messages from the engine.
    SwiftUI's new literals also need the translated dynamic word templates.
    ChineseInterface selects a phrase group by the first or last UTF-8 byte.
    """
    phrases = display["phrases"]
    known = {tuple(item["parts"]) for rules in phrases.values() for item in rules}
    for group, rules in list(phrases.items()):
        for rule in list(rules):
            parts = [brand(item, False) for item in rule["parts"]]
            if tuple(parts) in known:
                continue
            if group.startswith("p") and parts[0]:
                target = "p" + str(parts[0].encode()[0])
            elif group.startswith("s") and parts[-1]:
                target = "s" + str(parts[-1].encode()[-1])
            else:
                target = group
            phrases.setdefault(target, []).append(dict(rule, parts=parts))
            known.add(tuple(parts))

def read(path):
    try:return plistlib.loads(path.read_bytes())
    except plistlib.InvalidFileException:
        return plistlib.loads(subprocess.check_output(['plutil','-convert','xml1','-o','-',path]))
def write(path,blob):path.write_bytes(plistlib.dumps(blob,fmt=plistlib.FMT_BINARY))
def convert(app):
    results=Counter()
    update_theme(app)
    def display(v,key):
        new=brand(v)
        if new!=v:results[key]+=1
        assert not remaining(new),v[:56]
        assert re.findall(r'%[0-9$@ld.fius]*',new)==re.findall(r'%[0-9$@ld.fius]*',v)
        return new
    def fields(path,key):
        data=read(path)
        oldkeys=set(data)
        for k in data:
            if isinstance(data[k],str):
                data[k]=display(data[k],key)
        assert oldkeys==set(data)
        return data

    file=app/'BCDDisplay.plist'
    table=read(file)
    table['exact']={k:display(v,'exact')for k,v in table['exact'].items()}
    extras={'BCD':'GLaDiOS','BCD Dock':'GLaDiOS Dock','BCD DOCK':'GLaDiOS Dock','BCD Games':'GLaDiOS',
            'BCD GAMES':'GLaDiOS','BCD JIT':'GLaDiOS JIT','BCD JIT Helper':'GLaDiOS JIT 助手',
            'BCD Settings':'GLaDiOS 设置','BCD Log':'GLaDiOS 日志','BCD logs':'GLaDiOS 日志',
            'BCD Memory':'GLaDiOS 内存助手','About BCD':'关于 GLaDiOS','ABOUT BCD':'关于 GLaDiOS',
            'BCD Updates':'上游更新','BCD Update':'上游更新','BCD version':'GLaDiOS 版本'}
    extras.update({brand(k,False):v for k,v in extras.items()})
    for key,label in list(table['exact'].items()):
        if OLD.search(key) or 'iDeck' in key:table['exact'].setdefault(brand(key,False),label)
    table['exact'].update(extras)
    for collection in table['phrases'].values():
        for phrase in collection:
            phrase['words']=[display(word,'fragments')for word in phrase['words']]
    lookup_aliases(table)
    write(file,table)
    for file in list(app.glob('*.lproj/*.strings'))+list(app.glob('Settings.bundle/*.lproj/*.strings')):
        key=str(file.relative_to(app))
        values=fields(file,key)
        if key=='zh-Hans.lproj/Localizable.strings':
            for k,v in list(values.items()):
                if OLD.search(k) or 'iDeck' in k:values.setdefault(brand(k,False),v)
            values.update(extras)
        write(file,values)
    file=app/'Info.plist'
    info=read(file)
    configure_host(info)
    for k,v in list(info.items()):
        if k.endswith('UsageDescription') and isinstance(v,str):info[k]=display(v,'privacy')
    write(file,info)
    return dict(results)

