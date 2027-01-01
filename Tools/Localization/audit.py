#!/usr/bin/env python3
"""Read-only check of the resources actually shipped, including the pairing task."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import zipfile

ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'Tools/Build'))
from bilingual import validate_table
from branding import HELPERS, JIT_MESSAGES, check_assets, remaining
from locale_resources import LANGUAGES, HELPERS_EN, PURPOSES


def check_tunnel(info):
    if (info.get('CFBundleDisplayName') != 'GLaDiOS JIT' or info.get('CFBundleName') != 'GLaDiOS JIT'
            or info.get('CFBundleExecutable') != 'IDeckJITTunnel'
            or info.get('NSExtension', {}).get('NSExtensionPrincipalClass') != 'IDeckJITTunnel.PacketTunnelProvider'):
        raise ValueError('Tunnel has a stale product name or an incompatible entry point')

def decode(raw):
    try:
        return plistlib.loads(raw)
    except plistlib.InvalidFileException:
        return plistlib.loads(subprocess.run(['plutil','-convert','binary1','-o','-','-'],
                              input=raw,stdout=subprocess.PIPE,check=True).stdout)

def check(files, get, daily):
    failures=[]
    stats={}
    def require(condition, reason):
        if not condition:failures.append(reason)
    def visible(name, words):
        count=0
        for word in words:
            if not isinstance(word,str):continue
            count+=1
            if remaining(word):
                failures.append(name+' still uses the old brand in '+repr(word[:125]))
            if info.get("IDeckSigningRequest") and ('GetMoreRam' in word or 'paid developer account' in word):
                failures.append(name+' still uses the obsolete signing instructions')
        stats[name]=count
    info=decode(get("Info.plist"))
    require(info.get("CFBundleDisplayName")==info.get("CFBundleName")=="GLaDiOS","Wrong application name")
    scenes=info.get("UIApplicationSceneManifest",{}).get("UISceneConfigurations",{})
    visible("scenes",(scene.get("UISceneConfigurationName") for group in scenes.values() for scene in group))
    def bilingual(metadata):
        return (metadata.get("CFBundleDevelopmentRegion") == "en" and
                metadata.get("CFBundleLocalizations") == list(LANGUAGES))

    require(bilingual(info), "The host must support English and Simplified Chinese")
    for table in ("Localizable.strings", "InfoPlist.strings", "Settings.bundle/Root.strings"):
        directory = "Settings.bundle/" if table.startswith("Settings.bundle/") else ""
        en, zh = (decode(get(directory+lang+".lproj/"+Path(table).name)) for lang in LANGUAGES)
        try:
            validate_table(en, zh)
        except ValueError as reason:
            require(False, table + ": " + str(reason))
        if table == "Localizable.strings":
            for month, number in (("Jan", 1), ("Sep", 9), ("Nov", 11)):
                key = month + " 2026"
                require(en.get(key) == key and zh.get(key) == f"2026 年 {number} 月",
                        "Unpaired Steam client month: " + key)
        if table == "InfoPlist.strings":
            prompts = {k:v for k,v in info.items() if k.endswith("UsageDescription")}
            require(prompts == PURPOSES, "Missing or unexpected purpose string")
            for key,text in prompts.items():
                require(en.get(key) == text and re.search("[一-鿿]", zh.get(key,"")),
                        "Unpaired system prompt: "+key)
    require(get("Settings.bundle/Root.strings")==get("Settings.bundle/en.lproj/Root.strings"),
            "System preferences lack English fallback")
    for bundle,label in HELPERS.items():
        base = "PlugIns/"+bundle+".appex/"
        helper = decode(get(base+"Info.plist"))
        if daily:
            require(not any(key.startswith("UIRequiresFullScreen") for key in helper),
                    "Unexpected game window setting in "+bundle)
        require(bilingual(helper) and helper.get("CFBundleExecutable")==bundle and
                helper.get("CFBundleDisplayName")==helper.get("CFBundleName")==HELPERS_EN[bundle],
                "Invalid extension fallback: "+bundle)
        for lang,title in zip(LANGUAGES,(HELPERS_EN[bundle],label)):
            labels = decode(get(base+lang+".lproj/InfoPlist.strings"))
            require(labels.get("CFBundleDisplayName")==labels.get("CFBundleName")==title,
                    "Invalid extension title: "+bundle+" "+lang)
    tunnel="PlugIns/IDeckJITTunnel.appex/Info.plist"
    if tunnel in files:
        check_tunnel(decode(get(tunnel)))
    if daily:
        require(check_assets(info, files, get), "App icon or compiled in-app mark is missing or stale")
        require(not any(re.search(r'(?i)(?:bcd|ideck)(?:logo|mark|icon)\.png$',path) for path in files),
                "Legacy image in application bundle")
        helper=get("PlugIns/MadeiraJITHelper.appex/MadeiraJITHelper")
        require(all(k.encode() not in helper for k in JIT_MESSAGES if "BCD" in k) and
                "GLaDiOS 已与内置 JIT 助手正常断开。".encode() in helper,
                "Old JIT helper executable was packaged")
        visible("builtInThemes",(row.get("name") for row in json.loads(get("BCDThemes.json"))))
    for name in files:
        if re.fullmatch(r"(?:Settings\.bundle/)?[^/]+\.lproj/[^/]+\.strings",name):
            words=decode(get(name))
            visible(name,words.values())
            if name.endswith("/InfoPlist.strings"):
                require(not any(k.startswith('CFBundleIcon') for k in words), "Localized icon override in "+name)
                if "CFBundleDisplayName" in words:
                    require(words["CFBundleDisplayName"]=="GLaDiOS","Unexpected name in "+name)
    display=decode(get("BCDDisplay.plist"))
    visible("exact",display["exact"].values())
    phrases=[phrase for group in display["phrases"].values() for phrase in group]
    visible("phraseWords",(word for phrase in phrases for word in phrase["words"]))
    stats["phrases"]=len(phrases)
    require(all(len(x["parts"])==len(x["words"])==len(x["numbers"])+1 for x in phrases),
            "Phrase layout is inconsistent")
    options=decode(get("DeckOptions.plist"))
    original=json.loads((ROOT/"Tools/Localization/Options.zh-Hans.json").read_text())
    require(options["rows"]==original,"Missing or stale configuration text")
    for tag,expected in json.loads((ROOT/"Tools/Localization/ChoiceLabels.json").read_text()).items():
        require(options[tag]==expected,"Missing or stale "+tag)
    for key,(title,note) in options["rows"].items():
        require(re.search(r'[一-龥]',title) and not remaining(title+note),"Unlocalized option "+key)
    stats.update(options=len(original),summaries=sum(bool(v[1])for v in original.values()),
                 groups=len(options["groups"]),choices=len(options["labels"]))
    # The generated catalog retains English lookup keys. Check their UI labels in
    # DeckOptions above. Swift can inline literals up to 15 UTF-8 bytes. Test
    # those via check_display.py and rendered settings rather than binary scans.
    host=get(info["CFBundleExecutable"])
    # The menu already has an Uninstall label. Check the game page separately.
    for phrase in ["detail.uninstall", "卸载前会请你确认。", "Asks for confirmation before uninstalling."]:
        require(phrase.encode() in host, f"游戏详情页缺少卸载按钮标识或提示 / Missing Uninstall identifier or hint on the game page ({phrase})")
    for phrase in ["正在等待与 GLaDiOS 配对","GLaDiOS 配对码","请在本机「设置」中输入此配对码。",
                   "连接并开启 JIT","连接 VPN 并开启 JIT","查看配对步骤","检查 VPN 连接"]:
        require(phrase.encode() in host,"Missing in device executable: "+phrase)
    # Swift may encode short ASCII labels in instructions. Check the longer
    # descriptions in the executable and evaluate each compact label in
    # DisplayChecks.swift against the same restored source.
    for phrase in ["附上最近一次游戏日志","测试本机的 Apple 插帧性能","GLaDiOS Dock 已正常退出",
                   "登录页面并非由 GLaDiOS 打开","连接 Steam 商店超时","与 Steam 商店的连接中断",
                   "使用 OpenGL 的游戏","若使用 OpenGL 的游戏","Lossless Scaling 帧生成",
                   "2026 年 1 月版通过了较长时间","2026 年 9 月版适合需要新版","2026 年 11 月版提供额外的",
                   "通过「文件」导入或分享 GLaDiOS 配色方案","将恢复 GLaDiOS 默认配色","配置已购买的 Lossless Scaling",
                   "推荐先试 MetalFX 2×。","Lossless Scaling · 需单独购买",
                   "查看已打开的窗口并切换到前台","暂未找到适用的修复","导入原版 ZIP",
                   "手动修改配置后会暂停自动同步","无法确认当前分辨率，已保留配置",
                   "分辨率字段缺失、重复或格式不符","仅修正画幅与视野","标题页和部分过场仍可能有黑边",
                   "立即结束游戏","取消启动","JIT 分配提示",
                   "请选择小于 64 KB 的配色方案","游戏不支持手柄时自动切换到键鼠",
                   "左摇杆  X %+.2f  Y %+.2f","右摇杆  X %+.2f  Y %+.2f","扳机键  L %.2f  R %.2f",
                   "已开启自动调优","截图保存失败","游戏已请求手柄","无法验证模组记录","达到 Steam 订阅数量上限",
                   "当前网络无法解析商店地址","GLaDiOS 由 GeekerwanLab 独立维护","Includes work from BCD by thebcd69"]:
        require(phrase.encode() in host,"Missing host text: "+phrase)
    for phrase in ["GLaDiOS.interfaceLanguage", "GLaDiOS.interfaceLanguageChanged",
                   "January 2026: the client", "September 2026: for games", "November 2026: Valve's current client",
                   "Your GLaDiOS pairing code:", "Connect & Enable JIT", "Connect VPN & Enable JIT",
                   "View Pairing Steps", "Check VPN Connection", "Memory & Performance",
                   "Graphics & Display", "Stores & Accounts", "Advanced Settings",
                   "Test Apple frame interpolation on this device", "Left stick   X %+.2f",
                   "Right stick  X %+.2f", "Triggers     L %.2f", "Follow the device"]:
        require(phrase.encode() in host, "Missing English host text: "+phrase)
    framework=get("Frameworks/BCDChinese.framework/BCDChinese")
    require(b"GLaDiOS.interfaceLanguage" in framework and b"GLaDiOS.interfaceLanguageChanged" in framework,
            "Launch framework does not follow manual language changes")
    for phrase in ["重开 BCD","关闭 BCD","Reopen BCD","BCD 下次将跳过","Swipe BCD","BCD 已自带"]:
        require(phrase.encode() not in framework,"Old startup message: "+phrase)
    if daily:
        window_keys = {key for key in info if key.startswith("UIRequiresFullScreen")}
        require(window_keys == {"UIRequiresFullScreen~ipad"} and info["UIRequiresFullScreen~ipad"] is True,
                "Game orientation compatibility must be scoped to iPad")
        require(b'BCDLogo' not in host and b'iDeckLogo' not in host, "Former mark reference in UI")
        require(b'Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)' in host,
                "Required attribution missing")
        require(b"GLaDiOS-Loopback.conf" in host, "Wrong loopback export name")
        for phrase in ["BCD needs a restart", "Don't close BCD.", "Reinstall BCD with a development certificate.",
                       "BCD's Enable JIT button", "BCD JIT shortcut"]:
            require(phrase.encode() not in host, "Legacy alert copy: " + phrase)
        for text in (b"IDeckProbeDelay19",b"IDECK_PAD_FOCUS_PROOF19",b"IDeckWalk.json",
                     b"BCD_LOCAL_BENCH",b"DeckFixtures",b"DeckFactSample",b"BCD_LOCAL_TEST_REPORT",b"PadFocusProof19"):
            require(text not in host and text not in framework,"Test marker found: "+text.decode())
        require(not info.get("IDeckJITDiagnostics"),"Probe diagnostics enabled")
    print(json.dumps(stats,ensure_ascii=False,sort_keys=True))
    if failures:
        raise SystemExit("\n".join(failures[:22])+"\nTotal failures "+str(len(failures)))
    print("Display, pairing, configuration and launch checks passed")

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input",type=Path,help="Unpacked .app or IPA")
    parser.add_argument("--daily",action="store_true")
    args=parser.parse_args()
    if args.input.is_dir():
        check([p.relative_to(args.input).as_posix() for p in args.input.rglob('*') if p.is_file()],
            lambda f:(args.input/f).read_bytes(),args.daily)
    else:
        with zipfile.ZipFile(args.input) as archive:
            roots=[n[:-len('Info.plist')] for n in archive.namelist() if re.fullmatch(r'Payload/[^/]+\.app/Info\.plist',n)]
            if len(roots)!=1:raise ValueError("Expected one application")
            root=roots[0]
            if args.daily:
                check_tunnel(decode(archive.read('GLaDiOSKit/Optional/IDeckJITTunnel.appex/Info.plist')))
            check([n[len(root):] for n in archive.namelist() if n.startswith(root)],
                  lambda n:archive.read(root+n),args.daily)

if __name__=="__main__":main()
