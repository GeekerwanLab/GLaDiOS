# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Keep product releases separate from the pinned engine and local build IDs."""
import json
from pathlib import Path
import plistlib
import runpy

ROOT = Path(__file__).resolve().parents[2]
MANAGER = runpy.run_path(str(ROOT / 'scripts/release.py'))
RELEASE = 'GLaDiOSReleaseVersion'
UPSTREAM = 'GLaDiOSUpstreamVersion'
SHORT = 'CFBundleShortVersionString'


def metadata():
    # Use the release manager's parser. Apple's short version has no prerelease suffix.
    version = MANAGER['read_version']()
    if not version.isascii():
        raise ValueError('Expected ASCII version components')
    return {RELEASE: version, SHORT: version.partition('-')[0]}


def stamp(info):
    info.setdefault(UPSTREAM, info[SHORT])
    info.update(metadata())


def release_tag(info):
    """Repackaging an older IPA must not label it with the checkout's VERSION."""
    version = info.get(RELEASE)
    if version is None:
        return None
    pattern = MANAGER['SEMVER_RE']
    if (not isinstance(version, str) or not version.isascii() or not pattern.fullmatch(version)
            or version.partition('-')[0] != info.get(SHORT)):
        raise ValueError('Invalid GLaDiOS release metadata')
    return 'v' + version


def check_package(archive, extensions, kit, tunnel):
    expected = metadata()
    root = 'Payload/Madeira.app/'
    info = plistlib.loads(archive.read(root + 'Info.plist'))
    if (any(info.get(key) != value for key, value in expected.items())
            or info.get(UPSTREAM) != '0.1.1023' or info.get('CFBundleVersion') != '1023'):
        raise ValueError('Unexpected app release or engine version')
    for extension in extensions:
        directory = kit + '/Optional/' if extension == tunnel else root + 'PlugIns/'
        plugin = plistlib.loads(archive.read(directory + extension + '/Info.plist'))
        if plugin.get(SHORT) != expected[SHORT]:
            raise ValueError('Unexpected short version for ' + extension)


def integrate(replace, section, pairs):
    # Both About backends and the simulated update checker used to supply
    # unrelated build numbers. Always read the installed product's metadata.
    section('BCDSettingsAbout', '    var version: String { get }', '    /// The credits, BCD first', '')
    section('BCDSettingsLive', '    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"]',
            '    let licences = BCDAboutLive.bundledLicences()', '')
    section('BCDSettingsAbout', r'                    Text("版本 \(backend.version)',
            '                }\n                Spacer(minLength: 0)',
            '                    Text(verbatim: DeckRelease.current.about).font(BCDStyle.label(15)).monospacedDigit()\n')
    replace('BCDSettingsSections', r'Text("GLaDiOS \(checker.version)（\(checker.build)）")',
            'Text(verbatim: DeckRelease.current.title)')
    replace('BCDHUDLive', 'd.build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String',
            'd.build = DeckRelease.current.tag')
    replace('BCDHUDCore', 'text: "构建 " + build', 'text: "GLaDiOS " + build')

    # A report can come from a different device, and recommendation limits
    # compare engine build numbers. Neither describes the installed release.
    for field in ('context.build', 'report.context.build'):
        replace('BCDCompatibilityView', r' · GLaDiOS \(' + field + ')',
                r' · \(DeckRelease.engineBuild(' + field + '))')
    replace('BCDRecommendedCatalogView', 'Text(BCDRecommendedWords.buildLine(catalog.info))',
            'Text(verbatim: DeckRelease.current.title)')
    replace('BCDRecommendedCatalogView', 'title: "This build", value: info.build.map(String.init) ?? "Unknown"',
            'title: deckText("兼容层构建号", "Engine build"), value: info.build.map(String.init) ?? deckText("未知", "Unknown")')

    # Keep [build] log parsing, upstream checks and old package behavior intact.
    for name, old in [('Library', 'info["CFBundleShortVersionString"]'),
                      ('BCDUpdateCheck', 'info?["CFBundleShortVersionString"]'),
                      ('BCDUpdates', 'bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString")')]:
        replace(name, old, '(' + old.replace(SHORT, UPSTREAM) + ' ?? ' + old + ')')

    # GitHub checks query the upstream project, in both languages. The original
    # English strings would otherwise be branded as GLaDiOS release notices.
    def english(name, zh, en):
        key = (name + '.swift', '"' + zh + '"')
        if key not in pairs:
            raise ValueError('Missing upstream copy: ' + zh)
        pairs[key] = '"' + en + '"'

    for name in ('BCDSettingsAbout', 'BCDSettingsCore'):
        english(name, '上游版本', 'Upstream Updates')
    english('BCDSettingsAbout', '查看兼容层的上游发布记录和自动检查设置。',
            'View upstream releases and automatic check settings for the compatibility layer.')
    english('BCDSettingsCore', '检查兼容层的上游版本', 'Check for upstream compatibility layer updates')
    for zh, en in (
        ('查看上游发布页', 'View upstream release'),
        ('这里对比的是 GitHub 上游项目的版本。上游安装包不包含 GLaDiOS 的定制功能。GLaDiOS 不会自动下载或安装更新。',
         'This checks the upstream project on GitHub. Its packages lack GLaDiOS features. '
         'GLaDiOS never downloads or installs updates automatically.'),
        ('检查上游版本', 'Check upstream version'),
        ('每次启动 GLaDiOS 时查询一次上游版本。', 'Check the upstream version each time GLaDiOS starts.'),
        ('当前使用的上游版本已是最新。', 'The upstream component is up to date.'),
        (r'上游已发布 \(checker.latest?.version ?? "")。', r'Upstream version \(checker.latest?.version ?? "") is available.'),
    ):
        english('BCDSettingsSections', zh, en)
    english('BCDUpdates', '有新的上游版本', 'Upstream update available')
    english('BCDUpdates', '上游更新', 'Upstream')
    replace('BCDUpdates', '.accessibilityHint("Opens Settings at Updates")',
            '.accessibilityHint(deckText("打开设置中的上游版本", "Opens Upstream Updates in Settings"))')
    for prefix in ('.alert(', 'show('):
        replace('BCDLiveFrontEnd', prefix + '"Update available",',
                prefix + 'deckText("有新的上游版本", "Upstream update available"),')
    section('BCDUpdateCheck', r'        return "上游项目已发布 \(latest.version)',
            '    }\n\n    private static let session', r'''        return deckText("兼容层上游已发布 \(latest.version)。相关改动合入 GLaDiOS 后才会生效。",
                        "Upstream version \(latest.version) is available. Changes take effect once included in GLaDiOS.")
''')


def preview(data):
    start = data.index('    var version: String { "0.1.570" }', data.index('class BCDPreviewAbout:'))
    end = data.index('    let licences =', start)
    data = data[:start] + data[end:]
    # Offline mock of the upstream service, independent of the app release.
    build = json.loads((ROOT / 'Runtime/Base/provenance.json').read_bytes())['build']['version']
    for old, count, new in [('0.1.570', 1, '0.1.' + build), ('"570"', 1, '"' + build + '"'),
                            ('0.1.580', 2, '0.1.' + build)]:
        if data.count(old) != count:
            raise ValueError('Check the simulated upstream response: ' + old)
        data = data.replace(old, new)
    return data
