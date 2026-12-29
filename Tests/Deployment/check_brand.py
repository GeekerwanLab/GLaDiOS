#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Inspect restored views including engine-only branches the preview cannot invoke."""
import json
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools/Build'))
import app_version
import brand_copy
import branding


def check_release(app):
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    assert app_version.release_tag(info) == 'v' + (ROOT / 'VERSION').read_text().strip()
    for name, fragment in (
        ('BCDSettingsAbout', 'Text(verbatim: DeckRelease.current.about)'),
        ('BCDSettingsSections', 'Text(verbatim: DeckRelease.current.title)'),
        ('BCDSettingsSections', 'The upstream component is up to date.'),
        ('BCDRecommendedCatalogView', 'Text(verbatim: DeckRelease.current.title)'),
        ('BCDHUDLive', 'd.build = DeckRelease.current.tag'),
        ('BCDUpdates', 'GLaDiOSUpstreamVersion'),
        ('BCDUpdateCheck', 'GLaDiOSUpstreamVersion'),
        ('Library', 'GLaDiOSUpstreamVersion'),
    ):
        assert fragment in (app / (name + '.swift')).read_text(), name
    preview = app.parent / 'BCDPreview' / 'BCDSettingsPreviewData.swift'
    sample = app_version.preview(preview.read_text())
    assert 'Built 18 Oct 2026' not in sample and 'var version: String { "0.1.570" }' not in sample


def check_notifications(app):
    # Local notifications use the host's primary icon. Exercise this contract
    # on the restored product, including both download queues.
    paths = {
        'SteamDownloadBackground.swift': 'Steam 下载已完成。打开 GLaDiOS 即可开始游戏。',
        'BCDContent/BCDContentBackground.swift': r'\(store) 下载已完成。打开 GLaDiOS 即可开始游戏。',
        'JITPairing.swift': '请返回 GLaDiOS 完成 JIT 设置。',
        'BackgroundRun.swift': '请返回 GLaDiOS 继续游戏。',
    }
    for file, body in paths.items():
        source = (app / file).read_text()
        assert body in source and 'UNNotificationRequest(' in source, file
        assert not re.search(r'content\.(?:attachments|icon)\s*=|setAlternateIconName', source), file
    product = app.parent / 'GLaDiOS/App'
    settings = (product / 'Views/DeckInstallCheck.swift').read_text()
    assert 'DeckInstallCheck()' in (app / 'BCDSettingsAbout.swift').read_text()
    assert '测试通知图标' in settings and 'await DeckNotificationCheck.schedule()' in settings
    check = (product / 'Integration/DeckNotificationCheck.swift').read_text()
    assert 'gladios.notification.icon-check' in check and 'notificationSettings()' in check
    assert 'UNNotificationRequest(identifier: identifier' in check
    for forbidden in ('requestAuthorization', 'removeAll', 'removePending', 'removeDelivered',
                      'setAlternateIconName', 'content.sound', 'content.attachments'):
        assert forbidden not in check, forbidden


def main(app):
    catalog = app / 'Assets.xcassets'
    mark = catalog / 'GLaDiOSMark.imageset'
    assert not (catalog / 'BCDLogo.imageset').exists()
    assert json.loads((mark / 'Contents.json').read_bytes())['images'] == [
        {'filename': 'GLaDiOSMark.png', 'idiom': 'universal'}]
    assert (mark / 'GLaDiOSMark.png').read_bytes()[:8] == b'\x89PNG\r\n\x1a\n'
    wizard = (app / 'BCDSetupView.swift').read_text()
    assert wizard.count('DeckMark(decorative: false)') == 2
    titles = re.findall(r'DeckSetupHeading\(title: \(DeckLanguage\.isChinese \? "([^"]+)" : "[^"]+"\)\)', wizard)
    assert len(titles) == 10
    for title in ['本地连接', '开启 JIT', r'配对此 \(device)', '添加配对文件', '使用 StikDebug', '自动连接']:
        assert titles.count(title) == 1, title
    assert 'productHeading: true' in (app / 'BCDJIT.swift').read_text()
    assert 'DeckSetupHeading(title: title, compact: true)' in (app / 'BCDSectionKit.swift').read_text()
    pairing = (app / 'JITPairing.swift').read_text()
    assert 'static let hostName = "GLaDiOS"' in pairing
    assert pairing.count('task.updateTitle((DeckLanguage.isChinese ? "GLaDiOS 配对码') == 2
    assert 'notify((DeckLanguage.isChinese ? "GLaDiOS 配对码' in pairing
    assert pairing.count('Your GLaDiOS pairing code:') == 3
    assert 'DeckLanguagePicker()' in wizard
    assert 'DeckInterfaceLocale()' in (app / 'MadeiraApp.swift').read_text()
    check_release(app)
    check_notifications(app)
    assert 'appendingPathComponent("GLaDiOS-Loopback.conf")' in (app / 'JITNetwork.swift').read_text()
    assert 'Includes work from BCD by thebcd69 (https://github.com/thebcd69/bcd-games)' in (app / 'Library.swift').read_text()
    for target, label in {'Madeira': 'GLaDiOS', **branding.HELPERS}.items():
        info = plistlib.loads((app.parent / target / 'Info.plist').read_bytes())
        assert info['CFBundleDisplayName'] == info['CFBundleName'] == label
    for rows in brand_copy.scan(app):
        for row in rows:
            # Check copy independently of filenames, class names and the
            # source comments containing the mandatory attribution.
            assert not brand_copy.is_copy(row), (row['file'], row['line'])
            if row['call'] in ('Text', 'Label', 'Button', 'Image', 'navigationTitle', 'alert'):
                assert not set(row['parts']).intersection({'BCD', 'iDeck', 'BCDLogo', 'iDeckLogo'}), row['file']
    print('PASS setup and recovery views, notifications, pairing tasks, extension metadata and Swift display literals')


if __name__ == '__main__':
    main(Path(sys.argv[1]).resolve())
