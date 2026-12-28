# SPDX-License-Identifier: GPL-3.0-only
"""Build the same tables for GLaDiOS on devices and in the SwiftUI preview."""
from pathlib import Path
import json
import shutil
import plistlib
from branding import read,write,convert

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

def single_language(app):
    """The host is a Simplified Chinese edition, including on non-Chinese devices.

    Keep all existing lookup keys. Only staging resources of this target
    change. Leave extension, game, Steam, OS and framework locales alone.
    """
    info=read(app/"Info.plist")
    info["CFBundleDevelopmentRegion"]="zh-Hans"
    info["CFBundleLocalizations"]=["zh-Hans"]
    chinese=read(app/"zh-Hans.lproj/InfoPlist.strings")
    for key in info:
        if key.endswith("UsageDescription"):
            if key not in chinese:raise ValueError("Untranslated purpose string: "+key)
            info[key]=chinese[key]
    # Keep both English tables available for validation on a retry.
    system=app/'Settings.bundle'
    english=[]
    for root in (app,system):
        en=root/"en.lproj"
        zh=root/"zh-Hans.lproj"
        if en.exists():
            files=list(en.iterdir())
            for old in files:
                target=zh/old.name
                if not old.is_file() or old.suffix!='.strings' or not target.is_file():
                    raise ValueError("Unknown language asset: "+str(old))
                missing=read(old).keys()-read(target).keys()
                if missing:raise ValueError("Missing keys: "+str(sorted(missing)[:3]))
            english.append((en,files))
    # Settings.app loads its own bundle independently of the host app.
    # Provide an unlocalized fallback for systems without a language match.
    fallback=system/'zh-Hans.lproj/Root.strings' if system.is_dir() else None
    if fallback is not None and not fallback.is_file():
        raise FileNotFoundError(fallback)

    # A failed fallback copy must not remove the inputs needed on retry.
    if fallback is not None:
        shutil.copyfile(fallback,system/'Root.strings')
    write(app/"Info.plist",info)
    for en,files in english:
        for old in files:old.unlink()
        en.rmdir()

def compile_locale(app,*,preview=False):
    if preview:
        shutil.copytree(LOCAL/'Resources',app,dirs_exist_ok=True)
    base=json.loads((LOCAL/"zh-Hans.json").read_text())
    # The upstream language pack stays checksum-verifiable. Exclude retired
    # storefront prompts from both runtime tables, including formatted prompts.
    for group in ('exact', 'other'):
        base[group] = {k:signing_advice(v) for k,v in base[group].items() if 'itch.io' not in (k+v).lower()}
    for key,rules in base['phrases'].items():
        base['phrases'][key] = [r for r in rules if 'itch.io' not in ''.join(r['parts']+r['words']).lower()]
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
    single_language(app)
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
    invoke('xcrun','--sdk','iphonesimulator','swiftc','-swift-version','5','-sdk',sdk,
        '-target',f'{arch}-apple-ios18.0-simulator','-O','-emit-library',
        '-module-name','BCDChinese','-Xlinker','-install_name','-Xlinker',name,
        LOCAL/'LocalizedViews.swift',LOCAL/'ChineseInterface.swift','-o',framework/'BCDChinese')
    invoke('codesign','--force','--sign','-','--timestamp=none',framework)
    link(app/'GLaDiOSPreview')
    compile_locale(app,preview=True)
