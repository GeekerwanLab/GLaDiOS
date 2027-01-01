# SPDX-License-Identifier: GPL-3.0-only
"""Build the same tables for GLaDiOS on devices and in the SwiftUI preview."""
from pathlib import Path
import json
import shutil
import tempfile
from bilingual import validate_table
from branding import HELPERS, brand, read, write, convert

ROOT=Path(__file__).resolve().parents[2]
LOCAL=ROOT/"Runtime/Base/LocalChinese"

def signing_advice(text):
    """Update older help in the shipped translation, keeping upstream lookup keys intact."""
    if "GetMoreRam" not in text:
        return text
    return (text.replace("可使用 GetMoreRam（配合 SideStore 或 LiveContainer）提高上限，或用付费开发者账号签署 BCD。",
                         "请使用原账号和标识重新签名，再到「安装自检」核对内存授权。")
            .replace("请先用 GetMoreRam 添加权限，或用付费开发者账户签名，再发送报告。",
                     "发送报告前请在「安装自检」核对内存授权。")
            .replace("可使用 GetMoreRam 添加此权限，或用付费开发者账户签名。",
                     "请让签名工具为主程序申请提高内存上限，续签后再次自检。"))

LANGUAGES = ("en", "zh-Hans")
PURPOSES = {
    "NSMotionUsageDescription": "GLaDiOS uses device motion to steer or aim when you enable motion controls in a game.",
    "NSLocalNetworkUsageDescription": "GLaDiOS uses the local network to pair this device for JIT without a computer. If enabled, it can also download Steam games from a local PC or send live logs to your own devices on this Wi-Fi network.",
    "NSPhotoLibraryAddUsageDescription": "GLaDiOS saves your game screenshots to Photos. It never reads your photos.",
}
HELPERS_EN = {"MadeiraJITHelper": "GLaDiOS JIT Helper", "MadeiraMemoryHost": "GLaDiOS Memory Helper"}


def english_value(key):
    """Preserve upstream lookup keys and format specifiers, including old installs."""
    text = brand(key, False)
    if "GetMoreRam" in text:
        guidance = "Request Increased Memory Limit when signing the main app, then verify it in Installation Check."
        if "before sending a report" in text:
            return "This installation lacks Increased Memory Limit. Verify it in Installation Check before sending a report."
        text = text[:text.index(" Add ")] + " " + guidance
    return text


def check_staged_pair(root, names):
    """Check both staged inputs before publishing a fallback or rewriting any table."""
    for lang in LANGUAGES:
        directory = root / (lang + ".lproj")
        for path in directory.iterdir():
            if not path.is_file() or path.name not in names:
                raise ValueError("Unknown language asset: " + str(path))
    tables = {}
    for name in names:
        en, zh = (read(root / (lang + ".lproj") / name) for lang in LANGUAGES)
        missing = en.keys() - zh.keys()
        if missing:
            raise ValueError("Missing keys: " + str(sorted(missing)[:3]))
        tables[name] = (en, zh)
    return tables


def language_resources(app):
    """System-owned surfaces follow iOS, independently of the in-app override."""
    info = read(app / "Info.plist")
    info["CFBundleDevelopmentRegion"] = "en"
    info["CFBundleLocalizations"] = list(LANGUAGES)
    host = check_staged_pair(app, ("InfoPlist.strings", "Localizable.strings"))
    en, zh = host["InfoPlist.strings"]
    en.update(PURPOSES)
    zh["NSMotionUsageDescription"] = "在游戏中开启体感操控后，GLaDiOS 使用设备的运动数据控制方向盘或瞄准。"
    info["NSMotionUsageDescription"] = PURPOSES["NSMotionUsageDescription"]
    for key in info:
        if key.endswith("UsageDescription"):
            if not zh.get(key) or not en.get(key):
                raise ValueError("Missing bilingual purpose string: " + key)
            info[key] = en[key]
    for labels in (en, zh):
        labels["CFBundleName"] = labels["CFBundleDisplayName"] = "GLaDiOS"
    validate_table(en, zh)

    strings = host["Localizable.strings"][1]
    english = {k: english_value(k) for k in strings}
    validate_table(english, strings)
    plugins = []
    for name, title in HELPERS_EN.items():
        plugin = app / "PlugIns" / (name + ".appex")
        if not plugin.is_dir():
            continue
        data = read(plugin / "Info.plist")
        data.update(CFBundleDevelopmentRegion="en", CFBundleLocalizations=list(LANGUAGES),
                    CFBundleDisplayName=title, CFBundleName=title)
        plugins.append((plugin, data, (title, HELPERS[name])))

    # Settings.app chooses a language independently. Retain both input tables
    # for retries even when copying the unlocalized fallback fails.
    system = app / "Settings.bundle"
    if system.is_dir():
        settings = check_staged_pair(system, ("Root.strings",))
        validate_table(*settings["Root.strings"])
        shutil.copyfile(system / "en.lproj/Root.strings", system / "Root.strings")

    for lang, labels in zip(LANGUAGES, (en, zh)):
        write(app / (lang + ".lproj/InfoPlist.strings"), labels)
    write(app / "Info.plist", info)
    write(app / "en.lproj/Localizable.strings", english)
    for plugin, data, titles in plugins:
        write(plugin / "Info.plist", data)
        for lang, label in zip(LANGUAGES, titles):
            folder = plugin / (lang + ".lproj")
            folder.mkdir(exist_ok=True)
            write(folder / "InfoPlist.strings", dict(CFBundleDisplayName=label, CFBundleName=label))


def make_interface(out):
    """Keep the frozen baseline intact. Re-evaluate the choice on every render,
    even when the app and its launch framework initialized in different orders."""
    source = (LOCAL/'ChineseInterface.swift').read_text()
    guard = 'guard Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true,\n              let url'
    if source.count(guard) != 1:
        raise ValueError("Unknown language initialization")
    source = source.replace(guard, 'guard let url')
    i = source.index('        let missed = Launcher.start')
    j = source.index('        guard !value.isEmpty', i)
    source = (source[:i] + '        _ = Launcher.start\n        #endif\n'
              '        guard DeckLanguage.isChinese else { return value }\n' + source[j:])
    path = out/'ChineseInterface.swift'
    path.write_text(source)
    return path


def retired_prompt(key, label):
    # Keep the upstream archive intact. The in-app editor still uses local
    # layout storage and its own recovery messages.
    key = key.casefold()
    return ('itch.io' in key or 'itch.io' in label.casefold()
            or key.startswith(("add a layout from a file", "a layout someone shared with you,",
                               "saves it as a small file to send to a friend.",
                               "that file is not a bcd layout", "that file is too big to be a layout",
                               "that layout was made by a newer bcd", "that layout has no controls."))
            or "of that layout is not valid" in key
            or (key.startswith("that layout has ") and "controls; bcd reads at most" in key))


def compile_locale(app,*,preview=False):
    if preview:
        shutil.copytree(LOCAL/'Resources',app,dirs_exist_ok=True)
    base=json.loads((LOCAL/"zh-Hans.json").read_text())
    # Filter both runtime tables, including formatted prompts.
    for group in ('exact', 'other'):
        base[group] = {k:signing_advice(v) for k,v in base[group].items() if not retired_prompt(k, v)}
    for key,rules in base['phrases'].items():
        base['phrases'][key] = [r for r in rules if not retired_prompt(''.join(r['parts']), ''.join(r['words']))]
        for rule in base['phrases'][key]:
            rule['words'] = [signing_advice(word) for word in rule['words']]
    table={k:base[k] for k in ("exact","phrases")}
    strings={**table["exact"],**base["other"]}

    def merge_messages(messages, *, defaults=False):
        for key,label in messages.items():
            if defaults and (key in strings or key.replace('{}','%@') in strings):
                continue
            parts=key.split("{}")
            words=label.split("{}")
            assert label and len(parts)==len(words)
            if len(parts)==1:
                strings[key]=table["exact"][key]=label
            else:
                if parts[0]:group="p"+str(parts[0].encode()[0])
                elif parts[-1]:group="s"+str(parts[-1].encode()[-1])
                else:group="m"
                rules=table['phrases'].setdefault(group,[])
                if defaults and any(parts==r["parts"] for r in rules):
                    continue
                assert all(parts!=r["parts"] for r in rules),key
                rules.append(dict(parts=parts,words=words,numbers=[False]*(len(parts)-1)))
                fmt=key.replace('{}','%@')
                strings.setdefault(fmt,label.replace('{}','%@'))

    messages=ROOT/'Tools/Localization/Runtime.zh-Hans.json'
    if messages.is_file():
        merge_messages(json.loads(messages.read_text()))

    # Keep upstream and local entries. A library alert also includes the OS error.
    retry = "The config was reset, but the library wasn't saved. Choose “Reset to Recommended” to retry."
    translated = "配置文件已重置，但游戏库保存失败。请点按「恢复推荐设置」重试。"
    merge_messages({
        retry: translated,
        retry + '\n{}': translated + '\n{}',
        "The recommendation list is up to date.": "推荐清单已是最新。",
    }, defaults=True)
    write(app/'BCDDisplay.plist',table)
    write(app/'zh-Hans.lproj/Localizable.strings',strings)
    for path in app.glob("*.lproj/InfoPlist.strings"):
        labels=read(path)
        labels['CFBundleDisplayName']='GLaDiOS'
        if 'CFBundleName' in labels:labels['CFBundleName']='GLaDiOS'
        write(path,labels)
    counts=convert(app)
    language_resources(app)
    return counts

def build_preview(app,sdk,arch,invoke):
    """Use the same six text constructors. Skip the device-only launch helper."""
    from gladios_views import link, name
    framework=app/'Frameworks/BCDChinese.framework'
    framework.mkdir(parents=True,exist_ok=True)
    write(framework/'Info.plist',{
        'CFBundlePackageType':'FMWK','CFBundleExecutable':'BCDChinese',
        'CFBundleIdentifier':'local.ideck.preview.chinese',
        'CFBundleName':'BCDChinese','CFBundleVersion':'1',
        'CFBundleShortVersionString':'1.0','MinimumOSVersion':'18.0',
        'CFBundleSupportedPlatforms':['iPhoneSimulator']})
    with tempfile.TemporaryDirectory() as folder:
        invoke('xcrun','--sdk','iphonesimulator','swiftc','-swift-version','5','-sdk',sdk,
            '-target',f'{arch}-apple-ios18.0-simulator','-O','-emit-library',
            '-module-name','BCDChinese','-Xlinker','-install_name','-Xlinker',name,
            LOCAL/'LocalizedViews.swift', make_interface(Path(folder)), ROOT/'Core/DeckLanguage.swift',
            '-o',framework/'BCDChinese')
    invoke('codesign','--force','--sign','-','--timestamp=none',framework)
    link(app/'GLaDiOSPreview')
    compile_locale(app,preview=True)
