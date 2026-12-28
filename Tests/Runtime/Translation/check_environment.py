#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
"""Exercise the restored Wine configuration reader and the FEX options on macOS."""
from pathlib import Path
import argparse
import plistlib
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parents[2] / 'Tools/Build'))
import translator


def between(text, begin, end, pos=0):
    start = text.index(begin, pos)
    return text[start:text.index(end, start)]


def controls(kit):
    # Probe bits are private to this fixture. Keep RIP at 64 even in builds
    # that do not support it. The application uses only setting names.
    suffixes = ('SCALAR', 'BITFIELDS', 'SIMD', 'LEA', 'BRANCH_MOVES', 'SETCC',
                'RIP_LOADS', 'MOVMSKPS', 'BLEND_MASK', 'WOW64_ABSOLUTE_LOADS')
    names = ['GLADIOS_FEX_' + suffix for suffix in suffixes]
    keys, profiles = translator.options.fex_profiles()
    if keys != {'env.' + name for name in names}:
        raise ValueError('Update the independent FEX environment probes')
    rows = profiles[kit.profile][1] if kit else {}
    def mask(kind):
        return sum(1 << bit for bit, key in enumerate(names) if rows.get(key) in ('both', kind))
    requests = {'research-scalar': 1, 'research-scalar-rip': 1, 'research-vector': 384}
    lines = ['static constexpr const char *names[] = {', *(f'    "{name}",' for name in names), '};',
             f'static constexpr unsigned requests = {requests.get(kit.profile, 0) if kit else 0};',
             f'static constexpr unsigned supportedEC = {mask("arm64ec")};',
             f'static constexpr unsigned supportedWoW = {mask("wow64")};']
    return '\n'.join(lines)


def policy(kit, target, first):
    # The two added policy blocks set HostFeatures before creating a context.
    # Stop at the diagnostic calls. Test the exact predicates used in the PEs.
    patch = kit.patches[target + '.patch'].decode()
    added = '\n'.join(line[1:] for line in patch.splitlines() if line.startswith('+'))
    body = between(added, first, 'LogMan::Msg::IFmt(')
    if target == 'WoW64':
        body = 'bool AllowFolds {};\n' + between(added, 'AllowFolds = active', ';') + ';\n' + body
    return body


def game_fixture(app, root):
    """Run the two real file-selection gates and writer, not just a preselected path."""
    game = between((app / 'GameProfiles.swift').read_text(), 'struct GameProfile {', '    // MARK: The curated switches')
    extras = between((app / 'LibraryBCD.swift').read_text(), '        if let p = profile, p.hasSettings,',
                     '        // MetalFX:')
    desktop = between((app / 'ContentView.swift').read_text(), '        guard file.hasSettings, let url = file.url',
                      '        logStore.log("[bcd] Desktop:')
    launch = between((app / 'Library.swift').read_text(), '            let pairs = try MadeiraConfig.applyGame(',
                     '            if !pairs.isEmpty {')
    config = (app / 'MadeiraConfig.swift').read_text()
    text = config + '\nenum CoverStore { static func stableHash(_ path: String) -> UInt64 { 1 } }\n' + game + '}\n'
    installer = (app / 'DockInstallers.swift').read_text()
    text += 'enum Install {\n    static func flag(_ key: String) -> Bool { true }\n'
    text += between(installer, '    nonisolated static let installSessionDroppedKeys:', '\n') + '\n'
    text += between(installer, '    nonisolated static func applyInstallSessionConfig(', '\n    }') + '\n    }\n}\n'
    menu = (app / 'BCDSettingsAll.swift').read_text()
    if 'if !explicitEmpty && choice.value == current' not in menu:
        raise ValueError('An explicit empty value must not mark the default as selected')
    for source, start in [('BCDSettings', 'struct BCDSettingsChoice:'), ('BCDSettingsAll', 'struct BCDConfigEntry:')]:
        text += between((app / (source + '.swift')).read_text(), start, '\n}') + '\n}\n'
    display = (app / 'BCDSettingsCore.swift').read_text()
    text += 'enum BCDSettingsText {\n' + between(display, '    static func scrub(', '\n    }') + '\n    }\n}\n'
    text += '''struct SettingRow {
    let entry: BCDConfigEntry
    let value: String?
    let set: (String?) -> Void
''' + between(menu, '    private var choices: [BCDSettingsChoice]', '    private var menuRow:').replace('private var ', 'var ')
    text += between(menu, '    private func choose(', '    private func step(').replace('private func ', 'func ') + '}\n'
    for folder, count in [('document', 1), ('applicationSupport', 3)]:
        call = f'FileManager.default.urls(for: .{folder}Directory, in: .userDomainMask).first'
        if text.count(call) != count:
            raise ValueError('Recheck the private FEX test directory')
        text = text.replace(call, 'Optional(URL(fileURLWithPath: FileManager.default.currentDirectoryPath))')
    text += '''func exportDesktop(_ file: GameProfile) {
''' + desktop + '''}
func exportGame(_ applied: String?, _ own: String?, damage: Bool = false,
                desktop: Bool = false, tuning: String? = nil) throws {
        let windowsPath = "fixture.exe", temporary = false
        let profile: GameProfile? = GameProfile(windowsPath: windowsPath)
        profile!.text = own ?? ""
        if desktop {
            unsetenv("MADEIRA_CFG_GAME")
            exportDesktop(profile!)
        } else {
''' + extras + '''        }
        if damage { try Data([0xff, 0]).write(to: profile!.url!) }
        if let tuning {
            let overlay = profile!.url!.deletingLastPathComponent().appendingPathComponent("autotune-launch.cfg")
            try tuning.write(to: overlay, atomically: true, encoding: .utf8)
            setenv("MADEIRA_CFG_GAME", overlay.path, 1)
        }
        var gameConfigReady = true
        do {
''' + launch + '''        } catch {
            gameConfigReady = false
        }
        DeckFEXOptions.restoreEnvironment()
        if !gameConfigReady { DeckFEXOptions.skipDefaultsForLaunch() }
        if damage {
            let bytes = try Data(contentsOf: profile!.url!)
            precondition(bytes == Data([0xff, 0]))
        } else { precondition(profile!.text == (own ?? "")) }
}
'''
    dest = root / 'Game.swift'
    dest.write_text(text)
    return dest


def run(native, kit=None):
    app = native / 'app/Madeira'
    startup = between((app / 'MadeiraApp.swift').read_text(), '    init() {', '\n    }')
    if startup.index('DeckFEXOptions.captureInheritedEnvironment()') < startup.index('bootstrap.init()'):
        raise ValueError('Reserve launch memory before capturing process defaults')
    view = (app / 'ContentView.swift').read_text()
    sequence = between(view, '    private func runWineFullSequence(', '\n    }')
    if not (sequence.index('gameConfigReady = profile.applyEnvironment(') < sequence.index('DeckWindowsSession.apply(')
            < sequence.index('if !gameConfigReady || toolFolder != nil || keepInstallScript')
            < sequence.index('DeckFEXOptions.skipDefaultsForLaunch()') < sequence.index('self.startWineserver()')
            < sequence.index('self.startWineProcess()')):
        raise ValueError('Restore FEX defaults before starting Wine')
    if view.count('wine_process_start(') != 1 or view.count('self.startWineProcess()') != 1:
        raise ValueError('Recheck cleanup on every Wine launch path')
    library = (app / 'Library.swift').read_text()
    export = between(library, '    func applyEnvironment(', '\n    }')
    if not export.index('gameConfigReady = false\n            LogStore.shared.log("[game-cfg]') < export.index('return gameConfigReady'):
        raise ValueError('Propagate failed game config exports')
    for function in ('    private func finish() {', '    func launchFailed('):
        body = between(library, function, '\n    }')
        if 'DeckFEXOptions.restoreEnvironment()' not in body:
            raise ValueError('Missing FEX environment cleanup in ' + function.strip())
    bridge = (native / 'app/Madeira/WineProcessBridge.m').read_text()
    wine = (native / 'wine/dlls/ntdll/unix/env.c').read_text()
    blocks = {
        'controls': controls(kit),
        'filter': wine[wine.index('#define STARTS_WITH(var,str)'):
                       wine.index('\n}', wine.index('static BOOL is_ignored_env_var')) + 2],
        'locked': between(bridge, 'static int madeira_env_is_locked(', 'static int madeira_cfg_off_word('),
        'load': between(bridge, 'NSString *text = nil;', '/* madeira-bcd (upstream Madeira #567',
                        bridge.index('/* ml1062: environment exports')),
    }
    game_loop = blocks['load'].index('for (NSString *raw in [gtext')
    if 'gameCfg' in blocks['load'][game_loop:] or 'BOOL gameConfigReady' not in blocks['load'][:game_loop]:
        raise ValueError('Capture game file status before changing the environment')
    if blocks['load'].index('[madeira-env] game') >= blocks['load'].index('gladios_request_fex_defaults();'):
        raise ValueError('Apply FEX requests after user settings')
    if kit:
        blocks['ec'] = policy(kit, 'ARM64EC', 'const bool Folds =')
        blocks['wow'] = policy(kit, 'WoW64', 'const bool Eligible =')
    # NSData exposes const void*. The Objective-C reader's implicit pointer
    # conversion needs to be explicit when combined with the C++ predicates.
    blocks['load'] = blocks['load'].replace('= cfgData.bytes;', '= (const uint8_t *)cfgData.bytes;')
    with tempfile.TemporaryDirectory(prefix='gladios-fex-settings-') as tmp:
        root = Path(tmp)
        for key, code in blocks.items():
            (root / (key + '.inc')).write_text(code + '\n')
        exe = root / 'Probe.app/Contents/MacOS/check'
        exe.parent.mkdir(parents=True)
        info = {'CFBundleExecutable': 'check', 'CFBundleIdentifier': 'org.gladios.tests.options'}
        if kit:
            info.update(GLaDiOSFEXProfile=kit.profile, GLaDiOSFEXSeries=kit.series_sha256)
        (exe.parent.parent / 'Info.plist').write_bytes(plistlib.dumps(info))
        probe = root / 'settings.o'
        subprocess.run(['xcrun', 'clang++', '-std=c++20', '-fobjc-arc', '-O2', '-I', root,
                        *(['-DCHECK_STANDARD_FEX=1'] if kit else []),
                        '-c', here / 'FEXEnvironment.mm', '-o', probe], check=True)
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-O', '-j', '1', here / 'FEXCleanup.swift',
                        game_fixture(app, root),
                        here.parents[2] / 'Core/DeckLanguage.swift',
                        here.parents[2] / 'App/Integration/DeckFEXOptions.swift', probe,
                        '-lc++', '-framework', 'Foundation', '-o', exe], check=True)
        for language in ('zh-Hans', 'en'):
            folder = root / language
            folder.mkdir()
            subprocess.run([exe, '-GLaDiOS.interfaceLanguage', language], cwd=folder, check=True, timeout=60)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('native', type=Path)
    fex = parser.add_mutually_exclusive_group()
    fex.add_argument('--standard-fex', type=Path, metavar='CHECKOUT',
                        help='Also check the policy extracted from the pinned standard review kit')
    translator.add_research_options(parser, fex)
    args = parser.parse_args()
    kit = translator.research_kit(parser, args)
    if args.standard_fex:
        kit = translator.SourceKit(args.standard_fex, standard=True)
    run(args.native.resolve(), kit)
