# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Host copy, language-resource parity and stable interpreter boundaries."""
import importlib.util
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "Tools/Build"
LOCAL = ROOT / "Tools/Localization"
sys.path.insert(0, str(BUILD))
import bilingual
from branding import HELPERS, read, write
from locale_resources import (HELPERS_EN, LANGUAGES, PURPOSES, compile_locale, language_resources,
                              make_interface)

spec = importlib.util.spec_from_file_location("copy_check", LOCAL / "verify.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class WindowsLanguage(unittest.TestCase):
    @unittest.skipUnless(shutil.which("node"), "Requires Node.js to run the offline assistant")
    def test_browser_language_override_and_live_status(self):
        subprocess.run(["node", Path(__file__).with_name("windows_language.js")], check=True)


class MacLabLanguage(unittest.TestCase):
    def test_standalone_host_status_and_formats(self):
        lab = ROOT / "Runtime/MacLab"
        code = (lab / "DeckLab.m").read_text()
        literal = r'@"((?:[^"\\]|\\.)*)"'
        pairs = re.compile(r'labText\(\s*' + literal + r',\s*' + literal + r'\s*\)')
        messages = pairs.findall(code)
        self.assertTrue(messages)
        for zh, en in messages:
            self.assertRegex(zh, bilingual.HAN)
            self.assertTrue(en.strip())
            self.assertNotRegex(en, bilingual.HAN)
            self.assertEqual(bilingual.FORMAT.findall(zh), bilingual.FORMAT.findall(en), zh)
        # Keep the two fixed game titles separate from IDs and on-disk paths.
        self.assertIn("labText(title, englishTitle)", code)
        for source in [code, (lab / "DeckBG3.inc").read_text()]:
            self.assertRegex(source, r'const englishTitle = @"[A-Za-z]')
            remaining = re.sub(r'const title = ' + literal, "", pairs.sub("", source))
            for value in re.findall(literal, remaining):
                self.assertNotRegex(value, bilingual.HAN)
        self.assertNotRegex(pairs.sub("translated", code), r'self\.label\.text\s*=[^;]*@"')


class LanguageResources(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name)
        self.identity = {"CFBundleIdentifier": "org.ideck.games", "CFBundleExecutable": "Madeira"}
        write(self.app / "Info.plist", {**self.identity, **{key: "old" for key in PURPOSES}})
        for name in HELPERS:
            target = self.app / "PlugIns" / (name + ".appex")
            target.mkdir(parents=True)
            write(target / "Info.plist", {"CFBundleExecutable": name})
        compile_locale(self.app, preview=True)

    def test_host_prompts_settings_and_extensions_have_both_languages(self):
        app = self.app
        host = read(app/"Info.plist")
        for key, value in self.identity.items():
            self.assertEqual(host[key], value)
        self.assertEqual(host["CFBundleLocalizations"], ["en", "zh-Hans"])
        self.assertEqual(host["CFBundleDevelopmentRegion"], "en")
        for lang in LANGUAGES:
            labels = read(app / (lang+".lproj/InfoPlist.strings"))
            self.assertEqual(labels["CFBundleDisplayName"], "GLaDiOS")
            for key in PURPOSES:
                self.assertEqual(bool(bilingual.HAN.search(labels[key])), lang == "zh-Hans")
                self.assertEqual(host[key], PURPOSES[key])
            for bundle in HELPERS:
                target = app / "PlugIns" / (bundle+".appex")
                self.assertEqual(read(target/"Info.plist")["CFBundleExecutable"], bundle)
                label = read(target/(lang+".lproj/InfoPlist.strings"))["CFBundleDisplayName"]
                self.assertEqual(label, (HELPERS if lang == "zh-Hans" else HELPERS_EN)[bundle])
        system = app/"Settings.bundle"
        self.assertEqual(read(system/"Root.strings"), read(system/"en.lproj/Root.strings"))
        self.assertEqual(read(system/"Root.strings").keys(), read(system/"zh-Hans.lproj/Root.strings").keys())

    def test_local_layouts_keep_recovery_but_not_file_exchange_prompts(self):
        table = read(self.app / "BCDDisplay.plist")
        for entries in (table["exact"], read(self.app / "zh-Hans.lproj/Localizable.strings")):
            self.assertIn("The layouts file could not be read, so nothing is saved to it. It is left as it is.", entries)
            self.assertNotIn("Add a layout from a file", entries)
            self.assertNotIn("Saves it as a small file to send to a friend.", entries)
        for rules in table["phrases"].values():
            for rule in rules:
                self.assertNotIn("too big to be a layout", "".join(rule["parts"]))

    def test_template_gets_the_same_ipad_window_setting_as_the_preview(self):
        def window_settings(bundle):
            return {key: value for key, value in read(bundle / "Info.plist").items()
                    if key.startswith("UIRequiresFullScreen")}

        self.assertEqual(window_settings(self.app), {"UIRequiresFullScreen~ipad": True})
        for name in HELPERS:
            self.assertEqual(window_settings(self.app / "PlugIns" / (name + ".appex")), {})

    def test_unknown_system_permissions_are_rejected(self):
        path = self.app/"Info.plist"
        write(path, {**read(path), "NSExampleUsageDescription": "old"})
        with self.assertRaisesRegex(ValueError, "NSExample"):
            language_resources(self.app)

    def test_keys_format_placeholders_and_signing_advice(self):
        en, zh = [read(self.app / (lang+".lproj/Localizable.strings")) for lang in LANGUAGES]
        self.assertEqual(en.keys(), zh.keys())
        self.assertGreater(len(en), 8000)
        for key, value in en.items():
            self.assertFalse(bilingual.HAN.search(value), key)
            self.assertEqual(guard.FORMAT.findall(key), guard.FORMAT.findall(value), key)
            self.assertNotIn("GetMoreRam", value)
            self.assertNotIn("GetMoreRam", zh[key])
        self.assertEqual(en["About BCD"], "About GLaDiOS")
        self.assertEqual(zh["About BCD"], "关于 GLaDiOS")
        self.assertEqual(en["About GLaDiOS"], "About GLaDiOS")
        self.assertEqual(zh["About GLaDiOS"], "关于 GLaDiOS")

    def test_packaged_tables_require_values_and_match_both_format_strings(self):
        en = {"Downloading %@": "Downloading %@"}
        bilingual.validate_table(en, {"Downloading %@": "正在下载 %@"})
        for item in ("", " ", "正在下载 %d", "正在下载"):
            with self.assertRaises(ValueError):
                bilingual.validate_table(en, {"Downloading %@": item})
        with self.assertRaises(ValueError):
            bilingual.validate_table({"Downloading %@": "正在下载 %@"}, {"Downloading %@": "正在下载 %@"})
        with self.assertRaises(ValueError):
            bilingual.validate_table(en, {"Different key": "正在下载 %@"})

    def test_switch_does_not_cache_an_initial_chinese_only_flag(self):
        source = make_interface(self.app).read_text()
        self.assertNotIn("preferredLocalizations", source)
        self.assertLess(source.index("_ = Launcher.start"), source.index("guard DeckLanguage.isChinese"))
        self.assertLess(source.index("guard DeckLanguage.isChinese"), source.index("let d = data"))


class SourceCopyTests(unittest.TestCase):
    def test_profile_title_is_localized_and_distinct_from_the_layout_name(self):
        spec = importlib.util.spec_from_file_location("screens", LOCAL / "screens.py")
        screens = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(screens)
        for language, examples, mismatches in (
            ("en", ["Midnight Orange", "PORCELAIN ORANGE"], ["Arcade", "Arcade Ink", "深蓝橙眼"]),
            ("zh-Hans", ["深蓝橙眼", "瓷白橙眼"], ["街机", "街机纸白", "Midnight Orange"]),
        ):
            for title in examples:
                self.assertTrue(screens.stock_theme_visible(title.split(), language), title)
            for title in mismatches:
                self.assertFalse(screens.stock_theme_visible([title], language), title)

    def test_screenshot_checks_distinguish_legacy_keys_from_product_names(self):
        spec = importlib.util.spec_from_file_location("screens", LOCAL / "screens.py")
        screens = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(screens)
        for text in ("env.BCD_GOG_DLC = 0 in bcd.cfg", "'env.BCD GOG DLC= O' in",
                     "'env.BCD GOG DLC- O' in", "Open GLaDiOS"):
            self.assertFalse(screens.old_product_label(text), text)
        for text in ("Open BCD", "iDeck", "env.BCD GOG DLC", "env.BCD UNKNOWN = 0",
                     "env.BCD GOG DLC - options", "env.BCD GOG DLC = 0 in BCD", "Set env.BCD_GOG_DLC in iDeck"):
            self.assertTrue(screens.old_product_label(text), text)

    def test_reviewed_templates_are_complete(self):
        labels = json.loads((LOCAL/"English.json").read_text())
        self.assertGreater(len(labels), 400)
        for zh, en in labels.items():
            self.assertTrue(en.strip(), zh)
            self.assertFalse(bilingual.HAN.search(en), zh)
            self.assertEqual(zh.count("{}"), en.count("{}"), zh)
            self.assertEqual(guard.FORMAT.findall(zh), guard.FORMAT.findall(en), zh)

    def test_template_insertion_escapes_quotes_and_preserves_code(self):
        self.assertEqual(bilingual.template_literal('Open "{}"', [r'\(file.name)']), r'"Open \"\(file.name)\""')
        with self.assertRaisesRegex(ValueError, "interpolation"):
            bilingual.template_literal("Open", [r'\(file.name)'])

    def test_single_language_and_mismatched_interpolations_fail(self):
        row = dict(file="Panel.swift", line=4, call="Text", label="", context="", arguments=[])
        for text in ("Add a game", "添加游戏"):
            errors, _ = guard.check([{**row, "parts":[text]}])
            self.assertEqual(len(errors), 1)
        pair = {**row, "call":"deckText", "pair":4}
        zh = {**pair, "parts":["删除", ""], "arguments":[r'\(value)'], "argument":0}
        en = {**pair, "parts":["Delete ", ""], "arguments":[r'\(value)'], "argument":1}
        self.assertEqual(guard.check([zh,en]), ([],1))
        for invalid in ([{**zh, "parts":[""]}, en], [zh, {**en, "parts":[""]}],
                        [en, {**en, "argument":0}], [zh, {**zh, "argument":1}]):
            self.assertTrue(guard.check(invalid)[0])
        for label in ("title", "note", "message", "placeholder", "accessibilityLabel"):
            self.assertTrue(guard.check([{**row, "parts":["Continue"], "call":"Item", "label":label}])[0])
        errors, _ = guard.check([zh, {**en,"arguments":[r'\(other)']}])
        self.assertEqual(len(errors), 1)
