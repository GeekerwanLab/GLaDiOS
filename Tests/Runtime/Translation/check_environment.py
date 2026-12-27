#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
"""Exercise the restored Wine configuration reader and the six FEX options on macOS."""
from pathlib import Path
import subprocess
import sys
import tempfile

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parents[2] / 'Tools/Build'))
import translator


def between(text, begin, end, pos=0):
    start = text.index(begin, pos)
    return text[start:text.index(end, start)]


def policy(kit, target, first):
    # The two added policy blocks set HostFeatures before creating a context.
    # Stop at the diagnostic calls. Test the exact predicates used in the PEs.
    patch = kit.patches[target + '.patch'].decode()
    added = '\n'.join(line[1:] for line in patch.splitlines() if line.startswith('+'))
    return between(added, first, 'LogMan::Msg::IFmt(')


def run(native):
    kit = translator.SourceKit()
    bridge = (native / 'app/Madeira/WineProcessBridge.m').read_text()
    wine = (native / 'wine/dlls/ntdll/unix/env.c').read_text()
    blocks = {
        'filter': wine[wine.index('#define STARTS_WITH(var,str)'):
                       wine.index('\n}', wine.index('static BOOL is_ignored_env_var')) + 2],
        'locked': between(bridge, 'static int madeira_env_is_locked(', 'static int madeira_cfg_off_word('),
        'load': between(bridge, 'NSString *text = nil;', '/* madeira-bcd (upstream Madeira #567',
                        bridge.index('/* ml1062: environment exports')),
        'cleanup': between(bridge, 'unsetenv("GLADIOS_FEX_', 'unsetenv("MADEIRA_DINPUT_PAD")',
                           bridge.index('static void wine_session_end(void)\n{')),
        'ec': policy(kit, 'ARM64EC', 'const bool Folds ='),
        'wow': policy(kit, 'WoW64', 'const bool Eligible ='),
    }
    # NSData exposes const void*. The Objective-C reader's implicit pointer
    # conversion needs to be explicit when combined with the C++ predicates.
    blocks['load'] = blocks['load'].replace('= cfgData.bytes;', '= (const uint8_t *)cfgData.bytes;')
    with tempfile.TemporaryDirectory(prefix='gladios-fex-settings-') as tmp:
        root = Path(tmp)
        for key, code in blocks.items():
            (root / (key + '.inc')).write_text(code + '\n')
        exe = root / 'check'
        subprocess.run(['xcrun', 'clang++', '-std=c++20', '-fobjc-arc', '-O2', '-I', root,
                        here / 'FEXEnvironment.mm', '-framework', 'Foundation', '-o', exe], check=True)
        subprocess.run([exe], cwd=root, check=True, timeout=20)


if __name__ == '__main__':
    run(Path(sys.argv[1]).resolve())
