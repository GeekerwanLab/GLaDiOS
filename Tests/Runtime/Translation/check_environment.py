#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
"""Exercise the restored Wine configuration reader and the FEX options on macOS."""
from pathlib import Path
import argparse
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
    lines = ['static constexpr const char *names[] = {', *(f'    "{name}",' for name in names), '};',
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


def run(native, kit=None):
    app = native / 'app/Madeira'
    startup = between((app / 'MadeiraApp.swift').read_text(), '    init() {', '\n    }')
    if startup.index('DeckFEXOptions.captureInheritedEnvironment()') < startup.index('bootstrap.init()'):
        raise ValueError('Reserve launch memory before capturing process defaults')
    view = (app / 'ContentView.swift').read_text()
    sequence = between(view, '    private func runWineFullSequence(', '\n    }')
    if not (sequence.index('DeckWindowsSession.apply(') < sequence.index('self.startWineserver()')
            < sequence.index('self.startWineProcess()')):
        raise ValueError('Restore FEX defaults before starting Wine')
    if view.count('wine_process_start(') != 1 or view.count('self.startWineProcess()') != 1:
        raise ValueError('Recheck cleanup on every Wine launch path')
    library = (app / 'Library.swift').read_text()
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
        exe = root / 'check'
        probe = root / 'settings.o'
        subprocess.run(['xcrun', 'clang++', '-std=c++20', '-fobjc-arc', '-O2', '-I', root,
                        *(['-DCHECK_STANDARD_FEX=1'] if kit else []),
                        '-c', here / 'FEXEnvironment.mm', '-o', probe], check=True)
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-O', here / 'FEXCleanup.swift',
                        here.parents[2] / 'App/Integration/DeckFEXOptions.swift', probe,
                        '-lc++', '-framework', 'Foundation', '-o', exe], check=True)
        subprocess.run([exe], cwd=root, check=True, timeout=60)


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
