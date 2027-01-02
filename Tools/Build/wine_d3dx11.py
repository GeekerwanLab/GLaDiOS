# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Resolve the signed-off Wine source revision and its optional ARM64EC module."""
from dataclasses import dataclass
import json
from pathlib import Path
import re

if __package__:
    from .rdr2_runtime import cached, require, verify_delta
else:
    from rdr2_runtime import cached, require, verify_delta

LOCK = Path(__file__).resolve().parents[2] / 'deps.lock.json'
BASE = 'd1b93e4f62d70e6df7e5cb904625327c1d23204f'
FILES = {'dlls/d3dx11_43/d3dx11_43.spec', 'dlls/d3dx11_43/texture.c',
         'dlls/d3dx11_43/tests/d3dx11.c', 'include/d3dx11tex.h'}
SUMS, DELTA, INDEX, DLL = 'SHA256SUMS', 'd3dx11.diff', 'd3dx11.json', 'd3dx11_43-optin.dll'
ASSETS = (SUMS, DELTA, INDEX, DLL)


@dataclass(frozen=True)
class Module:
    path: Path
    sha256: str
    commit: str
    tag: str

    def provenance(self):
        return {'tag': self.tag, 'commit': self.commit, 'sha256': self.sha256}


def resolve(cache, offline, lock=LOCK):
    dep = json.loads(lock.read_bytes())['dependencies']['wine']
    pin = dep.get('d3dx11', {})
    hashes = pin.get('sha256', {})
    require(dep['repo'] == 'GeekerwanLab/wine' and dep['branch'] == 'gladios/main'
            and re.fullmatch(r'[0-9a-f]{40}', dep['commit'])
            and re.fullmatch(r'wine-[a-zA-Z0-9._-]{1,90}', pin.get('tag', ''))
            and set(hashes) == set(ASSETS) and hashes.keys() <= set(dep['release_assets'])
            and all(re.fullmatch(r'[0-9a-f]{64}', value) for value in hashes.values()), 'Wine D3DX11')
    folder = cache / 'wine' / hashes[SUMS]
    prefix = f"https://github.com/GeekerwanLab/wine/releases/download/{pin['tag']}/"
    data = {key: cached(folder / key, hashes[key], prefix + key, offline) for key in ASSETS}
    sums = {}
    for line in data[SUMS].decode('ascii').splitlines():
        match = re.fullmatch(r'([a-f0-9]{64}) [ *]([a-zA-Z0-9][a-zA-Z0-9_.+-]*)', line)
        require(match and match[2] not in sums, 'Wine ' + SUMS)
        sums[match[2]] = match[1]
    require(set(sums) == set(dep['release_assets']) - {SUMS}
            and all(sums.get(name) == hashes[name] for name in ASSETS if name != SUMS), 'Wine ' + SUMS)
    # Bind the published change list to the locked commit. The diff is for
    # verification only. No patch is applied to the restored Wine tree.
    verify_delta('wine', dep['commit'], data[DELTA], data[INDEX], BASE, FILES)
    return Module(folder / DLL, hashes[DLL], dep['commit'], pin['tag'])
