"""Brand contracts shared by the app, offline kit and release automation."""
import json
from pathlib import Path
import plistlib
import re
import struct
import sys
import unittest
from xml.etree import ElementTree as ET
import zipfile
import io
import tempfile

ROOT = Path(__file__).resolve().parents[2]
SKILL = ROOT / "Tools/Deploy/gladios-deploy"
sys.path.insert(0, str(SKILL / "scripts"))
sys.path.insert(0, str(ROOT / "Tools/Build"))
import branding
import brand_copy
import brand_windows
import deploy
import device_check


class BrandTests(unittest.TestCase):
    def test_shape_and_eye_match_in_all_vector_copies(self):
        def geometry(xml):
            svg = ET.fromstring(xml)
            self.assertEqual(svg.get("viewBox"), "0 0 1024 1024")
            parts = []
            for e in svg.iter():
                tag = e.tag.split("}")[-1]
                if tag == "path":
                    parts.append((tag, e.get("d"), e.get("fill-rule")))
                if tag == "circle":
                    parts.append((tag, e.get("cx"), e.get("cy"), e.get("r")))
            return sorted(parts)

        master = geometry((ROOT / "Assets/GLaDiOS.svg").read_bytes())
        self.assertEqual(len(master), 4)
        doc = ROOT / "Assets/AppIcon.icon"
        layers = [layer for group in json.loads((doc / "icon.json").read_bytes())["groups"]
                  for layer in group["layers"]]
        paths = [part for layer in layers for part in geometry((doc / "Assets" / layer["image-name"]).read_bytes())]
        self.assertEqual(sorted(paths), master)
        page = (SKILL / "Windows.html").read_text(encoding="utf-8")
        logo = re.search(r'<svg [^>]*viewBox="0 0 1024 1024".*?</svg>', page, re.S)[0]
        self.assertEqual(geometry(logo), master)
        # Use the SVG coordinate space for the dark tile, even when CSS
        # renders the whole icon at just 42 pixels on a white page.
        svg = ET.fromstring(logo)
        tile = svg.find('{*}rect')
        self.assertEqual([tile.get('width'), tile.get('height')], svg.get('viewBox').split()[2:])
        self.assertEqual(tile.get('fill'), 'url(#tile)')
        png = (ROOT / "Docs/gladios.png").read_bytes()
        self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
        self.assertEqual(struct.unpack(">IIBB", png[16:26]), (1024, 1024, 8, 2))

    def test_default_colors_match_the_approved_mark_and_offline_kit(self):
        svg = (ROOT / "Assets/GLaDiOS.svg").read_text().lower()
        swift = (ROOT / "Core/DeckPalette.swift").read_text().lower()
        kit = (SKILL / "Windows.html").read_text().lower()
        for name in ("eye", "navy", "shell"):
            rgb = re.search(rf"static let {name}: uint32 = 0x([0-9a-f]{{6}})", swift)[1]
            self.assertIn("#" + rgb, svg)
            self.assertIn("#" + rgb, kit.split("</style>")[0])

    def test_legacy_display_values_not_identifiers(self):
        self.assertEqual(branding.brand("退出 iDeck，打开 BCD"), "退出 GLaDiOS，打开 GLaDiOS")
        self.assertEqual(branding.brand("上游项目 BCD Games"), "上游项目 BCD Games")
        self.assertEqual(branding.brand("GLaDiOS"), "GLaDiOS")
        self.assertEqual(deploy.BASE, "org.ideck.games")
        self.assertEqual(deploy.EXTENSIONS[deploy.TUNNEL], ".IDeckJIT")

    def test_host_and_extension_mark_use_the_same_identity(self):
        view = (ROOT / "App/Views/DeckKit.swift").read_text()
        self.assertIn('Image("GLaDiOSMark")', view)
        self.assertNotIn('Image("BCDLogo")', view)
        self.assertIn('DeckMark()', (ROOT / "App/Views/DeckSetupHeading.swift").read_text())
        self.assertIn('GLaDiOSMark.imageset', (ROOT / "Tools/Build/simulator.py").read_text())
        self.assertEqual(4, sum("BCD" in text for text in branding.JIT_MESSAGES))
        for message in branding.JIT_MESSAGES.values():
            self.assertFalse(branding.remaining(message))

    @staticmethod
    def compiled_icons():
        def primary(*names):
            return {"CFBundlePrimaryIcon": {"CFBundleIconName": "AppIcon", "CFBundleIconFiles": list(names)}}
        return {"CFBundleIcons": primary("AppIcon60x60"),
                "CFBundleIcons~ipad": primary("AppIcon60x60", "AppIcon76x76")}

    def test_notification_icon_staging_replaces_template_and_keeps_identity(self):
        identity = {"CFBundleIdentifier": "org.ideck.games", "CFBundleVersion": "1023",
                    "CFBundleURLTypes": [{"CFBundleURLSchemes": ["ideckjitreturn"]}]}
        old = {**identity, "CFBundleIcons": {}, "CFBundleIconFile": "Old.png", "CFBundleIcons~ipad": {},
               "CFBundleIconFiles~iphone": ["LegacyIcon"]}
        info = old.copy()
        with tempfile.TemporaryDirectory() as folder:
            assets, app = Path(folder) / "icons", Path(folder) / "Test.app"
            assets.mkdir()
            app.mkdir()
            (assets / "icons.plist").write_bytes(plistlib.dumps({**self.compiled_icons(), "CFBundleVersion": "1"}))
            names = ("Assets.car", *branding.ICON_FILES)
            for name in names:
                (app / name).write_bytes(b"old")
                (assets / name).write_bytes(name.encode())
            (assets / names[-1]).write_bytes(b"")
            with self.assertRaises(ValueError):
                branding.stage_icons(app, info, assets)
            self.assertEqual(info, old)
            self.assertTrue(all((app / name).read_bytes() == b"old" for name in names))
            (assets / names[-1]).write_bytes(names[-1].encode())
            branding.stage_icons(app, info, assets)
            self.assertEqual(info, {**identity, **self.compiled_icons()})
            for name in names:
                self.assertEqual((app / name).read_bytes(), name.encode())

    def test_notification_icon_roles_and_packaged_files(self):
        icons = self.compiled_icons()
        self.assertEqual(branding.primary_icons(icons), icons)
        for key in icons:
            stale = self.compiled_icons()
            stale[key]["CFBundlePrimaryIcon"]["CFBundleIconName"] = "Old"
            for item in (stale, {k: v for k, v in icons.items() if k != key}):
                with self.assertRaises(ValueError):
                    branding.primary_icons(item)
        files = ["Assets.car", *branding.ICON_FILES]
        for bad in (files[:-1], files + [files[0]], files + ["AppIcon60x60@3x.png"]):
            self.assertFalse(branding.check_assets(icons, bad, lambda _: self.fail("bad file list accepted")))

    def test_same_appicon_name_does_not_mask_stale_catalog(self):
        mark = {"Name": "GLaDiOSMark", "PixelWidth": 256, "PixelHeight": 256}
        images = [dict(AssetType="Icon Image", Name="AppIcon", Idiom=d, Appearance=a, PixelHeight=1024, PixelWidth=1024)
                  for d in ("phone", "pad") for a in (None, "UIAppearanceDark", "ISAppearanceTintable")]
        layers = [dict(AssetType="IconGroup", Name="AppIcon/" + key) for key in ("Amber eye", "GLaDiOS")]
        stacks = [dict(AssetType="IconImageStack", Name="AppIcon", Appearance=a, Layers=layers)
                  for a in ("UIAppearanceLight", "UIAppearanceDark", "ISAppearanceTintable")]
        catalog = [mark, *images, *stacks]
        self.assertTrue(branding.check_catalog(catalog))
        for i in range(len(catalog)):
            self.assertFalse(branding.check_catalog(catalog[:i] + catalog[i+1:]))
        self.assertFalse(branding.check_catalog(catalog + [images[-1]]))
        self.assertFalse(branding.check_catalog(catalog + [{"Name": "BCDLogo"}]))
        self.assertFalse(branding.check_catalog(catalog[:-1] + [dict(stacks[-1], Layers=layers[:1])]))

    def test_bundle_fallback_and_scene_names_preserve_routes(self):
        item = {"CFBundleExecutable": "Madeira", "CFBundleIdentifier": "org.ideck.games",
                "CFBundleURLTypes": [{"CFBundleURLName": "iDeck JIT return",
                                      "CFBundleURLSchemes": ["ideckjitreturn", "bcd"]}]}
        scene = {"UISceneConfigurationName": "BCD TV", "UISceneDelegateClassName": "BCDTVSceneDelegate"}
        item["UIApplicationSceneManifest"] = {"UISceneConfigurations": {"external": [scene]}}
        branding.configure_host(item)
        branding.configure_host(item)
        self.assertIs(item["UIRequiresFullScreen~ipad"], True)
        self.assertNotIn("UIRequiresFullScreen", item)
        self.assertEqual(item["CFBundleName"], "GLaDiOS")
        self.assertEqual(item["CFBundleDisplayName"], "GLaDiOS")
        self.assertEqual(item["CFBundleExecutable"], "Madeira")
        self.assertEqual(item["CFBundleIdentifier"], "org.ideck.games")
        self.assertEqual(item["CFBundleURLTypes"], [{"CFBundleURLName": "GLaDiOS JIT return",
                                                     "CFBundleURLSchemes": ["ideckjitreturn", "bcd"]}])
        self.assertEqual(scene["UISceneConfigurationName"], "GLaDiOS TV")
        self.assertEqual(scene["UISceneDelegateClassName"], "BCDTVSceneDelegate")

    def test_rebranded_dynamic_phrases_retain_original_lookups(self):
        phrases = {"p66": [{"parts": ["BCD needs ", " MB"], "numbers": [True], "words": ["需要 ", " MB"]}],
                   "s68": [{"parts": ["", " › BCD"], "numbers": [False], "words": ["", " › GLaDiOS"]}]}
        for _ in range(2):
            branding.lookup_aliases({"phrases": phrases})
        self.assertEqual(phrases["p66"][0]["parts"][0], "BCD needs ")
        self.assertEqual(phrases["p71"][0]["parts"], ["GLaDiOS needs ", " MB"])
        self.assertEqual(phrases["s83"][0]["parts"], ["", " › GLaDiOS"])
        self.assertEqual(sum(map(len, phrases.values())), 4)
        self.assertEqual(phrases["p71"][0]["numbers"], [True])

    def test_token_spans_leave_interpolation_and_identifiers_alone(self):
        first, expression, second = '退出 BCD，', r'\(BCDDevice.value("iDeck.pad.visible"))', ' 重新打开 iDeck。'
        literal = '"' + first + expression + second + '"'
        lead = '// BCD copyright\nText('
        source = (lead + literal + ')').encode()
        left = len(lead.encode())
        row = dict(file='View.swift', line=2, context='', call='Text', label='',
                   parts=[first, second], literal=literal, offset=left, length=len(literal.encode()),
                   segments=[dict(offset=left+1, length=len(first.encode())),
                             dict(offset=left+1+len((first+expression).encode()), length=len(second.encode()))])
        updated, count = brand_copy.rewrite(source, [row])
        self.assertEqual(count, 2)
        self.assertEqual(updated.decode(), lead + '"退出 GLaDiOS，' + expression + ' 重新打开 GLaDiOS。")')
        with self.assertRaises(ValueError):
            brand_copy.rewrite(b' ' + source, [row])
        for value in ["iDeck.pad.visible", r"C:\ProgramData\BCD\Epic", "BCD_POOL_BSS_MB",
                      "Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)"]:
            self.assertFalse(brand_copy.is_copy({**row, "parts": [value]}))

    def test_generated_notes_do_not_modify_evidence_or_options(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            config = root / "ConfigCatalog.generated.swift"
            rules = root / "AutoTuneRules.generated.swift"
            config.write_text('ConfigOption(key: "env.BCD_HW", title: "About BCD", note: "Restart BCD")')
            rules.write_text(' "reason": "Restart BCD",\n "lead": "Open BCD Dock",\n "evidence": "from BCD"')
            brand_copy.generated_copy(root)
            self.assertIn('key: "env.BCD_HW", title: "About GLaDiOS", note: "Restart GLaDiOS"', config.read_text())
            self.assertIn('"lead": "Open GLaDiOS Dock"', rules.read_text())
            self.assertIn('"evidence": "from BCD"', rules.read_text())

    def test_windows_caption_rewrite_does_not_rename_protocol_paths(self):
        line = r'say("BCD Tools\nBCD Tests", "C:\\ProgramData\\BCD\\Runtimes", "Local\\BCD-runtimes-%s")'
        result = brand_windows.LITERAL.sub(brand_windows.display, line)
        self.assertEqual(result, line.replace("BCD Tools", "GLaDiOS Tools").replace("BCD Tests", "GLaDiOS Tests"))

    def test_new_shortcut_guide_and_feedback_copy(self):
        self.assertIn("上游", branding.brand("向 BCD 反馈这款游戏"))
        self.assertEqual(branding.brand("向 BCD 反馈这款游戏"), "向上游项目反馈这款游戏")
        self.assertEqual(branding.brand("打开 BCD Runtimes"), "打开 GLaDiOS Runtimes")

    def test_deployment_layout_rejects_mixed_kits(self):
        with zipfile.ZipFile(io.BytesIO(), "w") as archive:
            archive.writestr("iDeckKit/ideck-deploy/SKILL.md", "")
            self.assertEqual(deploy.kit_root(archive), deploy.LEGACY_KIT)
            archive.writestr("GLaDiOSKit/gladios-deploy/SKILL.md", "")
            with self.assertRaises(device_check.Problem):
                deploy.kit_root(archive)

    def test_no_stale_published_entry_points(self):
        for name in ("README.md", "AGENTS.md", "App/Views/DeckMemoryGuide.swift",
                     "Tools/Build/fetch_inputs.py", "Tools/Deploy/gladios-deploy/SKILL.md"):
            content = (ROOT / name).read_text(encoding="utf-8")
            self.assertNotRegex(content, r"(?i)(?:github\.com/GeekerwanLab|geekerwanlab\.github\.io)/ideck")
