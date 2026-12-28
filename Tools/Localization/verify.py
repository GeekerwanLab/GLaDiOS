#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Check the app's own Swift copy before assembling the upstream source."""
from collections import Counter, defaultdict
from pathlib import Path
import re
import sys
import subprocess

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/"Tools/Build"))
from brand_copy import scan
from bilingual import FORMAT, HAN

# All exceptions are bound to a specific purpose or fixed spelling. These
# values are not English UI sentences and must not be translated in storage.
CONSTANTS = {
    # Stored graphics identifier. .title localizes it for display.
    "DeckTunePolicy.swift": {"其他"},
    # Local calendar branches keyed by the resolved locale (see date_labels.py).
    "DeckTuneDates.swift": {"{}年{}月{}日", "上午", "下午", "凌晨", "清晨", "早上", "中午", "晚上"},
    "DeckSession.swift": {"完整手柄", "键盘和鼠标", "方向键 + Z / X / C"},
    "DeckToolRun.swift": {"程序所在目录", "游戏安装目录", "自动（优先游戏设置）", "关闭", "桌面 OpenGL（Zink）"},
    "DeckFileChanges.swift": {"保存下载", "应用差分补丁", "删除", "解压", "重命名", "新建文件夹", "导入文件", "移动", "复制"},
    "DeckVPNPlan.swift": {" 连接", " 断开"},
    "DeckFactText.swift": {" 位", "约 ", "标准", "自动调整", "已开启自动调优", "推荐配置", "自定义"},
    "DeckLanguagePicker.swift": {"简体中文"},
    "DeckWineFonts.swift": {"中文菜单文件夹补丁安装导入确定取消游戏设置退出日本語"},
}
UI_CALLS = {"Text", "Button", "Label", "Menu", "TextField", "Picker", "Toggle", "LabeledContent",
            "Link", "Section", "navigationTitle", "confirmationDialog", "alert",
            "accessibilityLabel", "accessibilityValue", "accessibilityHint"}
UI_ARGUMENTS = {"title", "subtitle", "message", "description", "detail", "hint", "placeholder",
                "help", "prompt", "text", "titleKey", "note", "buttonLabel", "accessibilityLabel"}
TECHNICAL = {"GLaDiOS", "SHA-256", "HDR10 · BT.2020/PQ", "Noto Sans CJK SC", "Esc", "OpenGL"}


def check(rows):
    pairs = defaultdict(dict)
    errors = []
    for r in rows:
        file = Path(r["file"]).name
        value = "{}".join(r["parts"])
        where = f'{r["file"]}:{r["line"]}'
        if r.get("pair") is not None:
            pairs[r['pair']][r['argument']] = (r, value)
            if r["argument"] == 1 and HAN.search(value):
                errors.append(f"{where} Chinese text in the English argument")
            continue
        if r["call"] == "deckText":
            continue
        if HAN.search(value):
            # Fixture game catalogs store both titles for search and switch
            # the visible name via deckText. The names are not UI sentences.
            if file == "PreviewData.swift" and (r["call"] == "steam" or r["label"] == "searchAliases"):
                continue
            if value in CONSTANTS.get(file, set()):
                continue
            if file == "DeckSettings.swift" and r["context"] == "keywords":
                if not re.search("[a-zA-Z]", value):
                    errors.append(f"{where} include both languages in search aliases")
                continue
            if file == "DeckFactText.swift" and r["context"] in ("title", "value"):
                continue
            if r["call"] == "replacingOccurrences" and file in ("DeckSessionMenu.swift", "DeckFXProfile.swift", "DeckMetalFXPlan.swift"):
                continue
            errors.append(f"{where} missing English copy for {value[:44]!r}")
        elif (((r["call"] in UI_CALLS and r["label"] in ("", "verbatim", "title", "message"))
               or r["label"] in UI_ARGUMENTS)
              and re.search("[A-Za-z]{2}", value) and value not in TECHNICAL):
            # A dictionary subscript inside a Text initializer is not its title.
            if (file, value) not in {("DeckFilePanel.swift", "exe"), ("DeckInstallCheck.swift", "written"),
                                     ("DeckLibrary.swift", "launcher.battlenet"), ("DeckResolutionPicker.swift", "saved")}:
                errors.append(f"{where} missing Chinese copy for {value[:44]!r}")
    for pair in pairs.values():
        if len(pair) != 2:
            continue  # One language may be a property, e.g. a legacy rawValue.
        (left, zh), (right, en) = pair[0], pair[1]
        where = f'{left["file"]}:{left["line"]}'
        if not en.strip() and zh.strip():
            errors.append(f"{where} empty English translation")
        if not zh.strip() and en.strip():
            errors.append(f"{where} empty Chinese translation")
        if re.search("[A-Za-z]{2}", zh) and not HAN.search(zh) and zh not in TECHNICAL:
            errors.append(f"{where} expected Chinese in the first argument")
        if Counter(left["arguments"]) != Counter(right["arguments"]) or FORMAT.findall(zh) != FORMAT.findall(en):
            errors.append(f"{where} unmatched interpolation or format specifier in {zh[:40]!r}")
    return errors, len(pairs)


def main():
    errors, count = [], 0
    roots = [ROOT/"App", ROOT/"Core", ROOT/"Runtime/Mods", ROOT/"Runtime/MacLab", ROOT/"Extensions",
             ROOT/"Tests/Simulator"]
    # SwiftParser accepts invalid enum raw values for syntax recovery. Make the
    # compiler reject computed raw values even in iOS-only source and overlays.
    sources = sorted(path for root in roots for path in root.rglob("*.swift"))
    subprocess.run(["xcrun", "--sdk", "iphoneos", "swiftc", "-frontend", "-parse",
                    "-target", "arm64-apple-ios18.0", "-parse-as-library", *sources], check=True)
    for rows in scan(roots[0], None, roots[1:]):
        issues, total = check(rows)
        count += total
        errors.extend(issues)
    if not count:
        raise SystemExit("No Swift language choices found")
    print(f"Checked {count} bilingual calls. {len(errors)} findings.")
    if errors:
        raise SystemExit("\n".join(errors))


if __name__ == "__main__":
    main()
