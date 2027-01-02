#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Test visible words, including interpolated captions absent from string tables.

Input is a fixture-only run from Tests/Simulator/controller.py --sections --screens
--layouts followed by ScreenText.swift. There is no network or device access here.
"""
import argparse
import json
import re
import unicodedata
from pathlib import Path

def compact(text):
    return ''.join(c for c in unicodedata.normalize('NFKC',text).casefold() if c.isalnum())

# On compact screens Vision may drop underscores and read "= 0" as "- O".
# Only recognize assignments to keys that actually exist in the catalog.
_environment_keys = (
    re.escape(key).replace("_", "[_ ]")
    for key in json.loads(Path(__file__).with_name("Options.zh-Hans.json").read_text())
    if key.startswith("env.BCD_")
)
_assignment = re.compile(r"\b(?:" + "|".join(_environment_keys) + r")(?=\s*(?:=|-\s*[01O]\b))", re.I)

def old_product_label(line):
    visible = _assignment.sub("", line)
    visible = re.sub(r"(?i)\bbcd[.]cfg\b|\b(?:env[.])?BCD_[a-z0-9_]+\b", "", visible)
    return bool(re.search(r'(?i)(?<![a-z0-9])(?:bcd|ideck)(?![a-z0-9])', visible))

# Exclude licence notices, technical names and unmodified game titles. Match
# distinctive fragments rather than full sentences, so wrapping and OCR
# punctuation do not hide a regression.
phrases=(
    'Background CPU limit', 'Play the game sound', 'While a game runs in the background',
    'Enable JIT', 'Pair with BCD', 'Pairing complete', 'Waiting to pair with',
    'Test Apple frame interpolation', 'Finds out what iOS', 'The result is also in the log',
    'Attach my last game', 'with every bug report','The log goes too','user names e-mail',
    'Turning it on adds this device','Off Games download from', 'BCD Dock ended without errors',
    'A fork of Madeira', 'Built 18 Oct', 'Games without a list of their own',
    'Custom Layout 1', 'Copy made 312 files', 'Before reconfigure', 'OpenGL games',
    'A game that draws with OpenGL','For frame generation with your own copy',
    'BCD asks Steam whether','The purchase is checked again', 'January 2026',
    'It stays off until Desktop', 'Remote control', 'Desktop OpenGL',
    'Arcade Ink', 'Arcade Paper', 'BCD Violet', 'Frame generation with your copy',
    'What GLaDiOS keeps', "GLaDiOS's log", 'This game uses them as they are',
    'no list for this game exists yet', "GLaDiOS's tested settings for",
    'This game has no recommended settings yet',
    'Use BCD Violet','Choose a color profile','Check my Steam purchase again',
    'Left stick','Right stick','Triggers','Left shoulder','Right shoulder','8 directions',
    'Move the view left','Move the view right','Show touch controls','Hide touch controls',
)
# Only the deliberate query typed by the tester can remain in Chinese.
# Other user-supplied text (such as game artwork) needs a manual review.
queries = {"library-mac-search": "星际探险", "directory-bar": "悬浮栏", "directory-zh": "内存与性能",
           "directory-novel": "视觉小说", "directory-novel-open": "视觉小说", "tune-search": "自动优化", "directory-effects-portrait": "滤镜", "options-find-arrow": "存档与文件",
           "directory-overrides": "仅看已设置", "options-find-performance-back": "性能探索",
           "options-find-performance-absent": "性能探索", "options-find-overlay": "悬浮窗",
           "options-find-upscaling": "超分", "options-find-no-upscaling": "超分",
           "options-find-spatial-saved": "纯空域超分",
           "directory-overlay": "悬浮窗", "directory-touch": "触控", "directory-edit": "编辑布局",
           "directory-backup": "存档备份", "directory-export": "导出日志", "directory-live": "实时日志",
           "directory-running": "后台", "directory-gamepad": "手柄", "directory-virtual": "虚拟手柄"}
english_terms = {
    "options-quick": ("Game Options", "Settings", "Manage", "Resolution", "Frame-rate limit", "Frame Generation", "Upscaling"),
    "options-upscaling": ("Two-Stage MetalFX Upscaling", "Spatial Upscaling Only", "DLSS"),
    "options-settings": ("Display", "Controls", "Sound"),
    "options-manage": ("Saves & Files", "Library & Versions", "Uninstall"),
    "options-find-fps": ("Matching Options", "Frame-rate limit"),
    "options-find-presets": ("Game Presets", "Reset to Recommended"),
    "directory-first": ("Graphics & Display", "Controls & Input", "More", "Support"),
    "directory-effects": ("Visual Effects", "Default preset"),
    "directory-overlay": ("Show Floating Bar",),
    "directory-backup": ("Back up every save",),
    "directory-export": ("Export GLaDiOS",),
    "expand-logAccess": ("Live Log Connection",),
    "expand-diagnostics": ("Detailed logs",),
    "options-confirm": ("Uninstall", "Cancel"),
    "uninstall-page": ("Uninstall", "Game Options"),
    "uninstall-ask": ("Uninstall", "Cancel", "frees 3.8 GB"),
    "options-paper": ("Cloud", "Not checked"),
    "options-confirm-paper": ("Uninstall Black Myth", "Cancel"),
    "facts-download": ("Download size", "Install size", "About"),
    "install-low": ("Estimated install size", "17.5 GB", "14 GB", "3.5 GB"),
    "install-external": ("17.5 GB", "USB", "unknown"),
    "install-unknown": ("Install size unknown", "14 GB"),
    "facts-custom": ("32-bit", "Your own"),
    "facts-automatic": ("64-bit", "Auto-tune on"),
    "expand-allocation": ("JIT pool",),
    "end-graphics": ("OpenGL",),
    "vertical-developer": ("Left stick", "Right stick", "Triggers"),
    "cpu-left": ("Done",),
    "cpu-touch": ("Done",),
    "shop-timeout": ("Timed out",),
    "language": ("Language", "System"),
}


def stock_theme_visible(rows, language):
    titles = {
        "en": ("Midnight Orange", "Porcelain Orange"),
        "zh-Hans": ("深蓝橙眼", "瓷白橙眼"),
    }
    text = compact(" ".join(rows))
    return any(compact(title) in text for title in titles[language])


def inspect_english(page, rows, settings):
    text = compact(" ".join(rows))
    failures = []
    if settings and len(re.findall("[a-z]", text)) < 20:
        failures.append((page, "too little English text"))
    for line in rows:
        visible = compact(line).replace(queries.get(page, " "), "")
        if re.search("[一-鿿]{2,}", visible):
            failures.append((page, "review Chinese text: " + line[:100]))
    for phrase in english_terms.get(page, ()):
        if compact(phrase) not in text:
            failures.append((page, "Missing " + phrase))
    return failures


def inspect(folder):
    words=json.loads((folder/'snapshot.ocr.json').read_text())
    reports={file.stem for file in folder.glob('*.json') if file.stem!='snapshot.ocr' and file.with_suffix('.png').is_file()}
    if not words or reports!=set(words):raise ValueError('Incomplete screen set')
    failures=[]
    settings=0
    chinese={}
    for page,rows in sorted(words.items()):
        text=compact(' '.join(rows))
        if len(text)<8:failures.append((page,"no readable content"))
        # About and its sidebar variant include the mandatory upstream
        # credit. No other screen should present the old product labels.
        if not (page.endswith("-about") or page == "sidebar"):
            for line in rows:
                # Do not rename the actual config filename or environment keys.
                if old_product_label(line):
                    failures.append((page, "old product name: "+line[:80]))
        is_settings=page.startswith(('page-','end-','start-','vertical-')) or page in ('portrait','cpu','sidebar','edit','storage','cpu-touch','cpu-left','cpu-confirm','theme','advanced','auto','manual','conflict','unpaired')
        if is_settings:
            settings+=1
        trace = json.loads((folder/(page+".json")).read_text())
        language = (trace.get("steps") or [{}])[-1].get("language", "zh-Hans")
        if page == "theme" and language in ("zh-Hans", "en") and not stock_theme_visible(rows, language):
            failures.append((page, "Localized theme title not visible"))
        if language == "en":
            failures.extend(inspect_english(page, rows, is_settings))
            continue
        if language != "zh-Hans":
            failures.append((page, "unexpected interface language " + str(language)))
            continue
        chinese[page] = rows
        if is_settings and len(re.findall('[一-龥]',text))<9:
            failures.append((page,"too little Chinese text"))
        for phrase in phrases:
            if compact(phrase) in text:failures.append((page,phrase))
        # Review new explanatory paragraphs. This matcher ignores Chinese
        # text mixed with real product names and most code/identifier labels.
        if page.startswith(('page-','end-','start-','vertical-')) or page in ('sidebar','cpu','portrait'):
            for line in rows:
                if ('github' in line.lower() or '@' in line or re.search('[一-龥]',line)
                    or re.search(r'(?:\.txt|\.exe|^env\.)',line,re.I)):
                    continue
                if len(re.findall(r"\b[a-zA-Z]{2,}\b",line))>=8:
                    failures.append((page,"review text: "+line[:100]))
    total = len(words)
    words = chinese
    for key,expected in {
            'language': ('语言','跟随系统'),
            'recommended-filter': ('条配置',),
            'options-quick': ('游戏选项','推荐','设置','管理','分辨率','帧率上限','帧生成','超分'),
            'options-upscaling': ('MetalFX 分级超分','纯空域超分','DLSS'),
            'options-settings': ('显示','操控','声音'),
            'options-manage': ('存档与文件','游戏库与版本','卸载'),
            'options-find-fps': ('匹配选项','帧率上限'),
            'options-find-presets': ('游戏预设','恢复推荐设置'),
            'directory-first': ('图形与显示','控制与输入','更多','支持'),
            'directory-effects': ('画面滤镜','预设'),
            'directory-overlay': ('显示游戏悬浮栏',),
            'directory-backup': ('备份全部存档',),
            'directory-export': ('导出GLaDiOS运行日志',),
            'expand-logAccess': ('实时日志连接选项',),
            'expand-diagnostics': ('详细日志',),
            'options-confirm':('卸载','取消'),
            'uninstall-page':('卸载','游戏选项'),
            'uninstall-ask':('卸载','取消','可释放3.8GB'),
            'options-paper':('云存档','尚未检'),
            'options-confirm-paper':('卸载黑神话','取消'),
            'facts-download':('下载大小','安装后占用','约'),
            'install-low':('预计占用','175gb','14gb','35gb'),
            'install-external':('175gb','usb','可用空间未知'),
            'install-unknown':('安装大小未知','14gb'),
            'facts-custom':('32位','自定义'),
            'facts-automatic':('64位','已开启自动调优'),
    }.items():
        if key not in words:continue
        text=compact(' '.join(words[key]))
        for item in expected:
            if compact(item) not in text:failures.append((key,'Missing '+item))
        for phrase in ('Download size','Size on this device','Your own','Auto-tune on','32-bit','64-bit'):
            if compact(phrase) in text:failures.append((key,phrase))
    if 'vertical-developer' in words:
        text=compact(' '.join(words['vertical-developer']))
        for label in ('左摇杆','右摇杆','扳机'):
            if label not in text:failures.append(('vertical-developer','Missing '+label))
    # Switching to a controller keeps the same touch exit available.
    for page in ('cpu-left','cpu-touch'):
        if page in words and not any('完成' in compact(t) for t in words[page]):
            failures.append((page,'Missing touch exit in settings'))
    if 'expand-allocation' in words:
        if not any('代码池' in compact(t) for t in words['expand-allocation']):
            failures.append(('expand-allocation','Chinese code-pool title not visible'))
    if 'end-graphics' in words and not any('opengl' in compact(t) for t in words['end-graphics']):
        failures.append(('end-graphics','OpenGL frame missing'))
    if 'shop-timeout' in words and '超时' not in compact(' '.join(words['shop-timeout'])):
        failures.append(('shop-timeout','Missing localized timeout'))
    print(f"{folder.name}: {total} screens ({total-len(chinese)} en, {len(chinese)} zh-Hans), {settings} settings states, {len(failures)} findings.")
    for page,msg in failures[:24]:print(page,msg)
    return len(failures)
if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('runs',type=Path,nargs='+')
    raise SystemExit(int(sum(inspect(run) for run in parser.parse_args().runs)>0))
