# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Apply the two reviewed runtime deltas to a disposable, restored BCD tree."""
from functools import partial
import hashlib
import json
from pathlib import Path
import re
import subprocess

if __package__:
    from . import engine_download, fetch_inputs
else:
    import engine_download
    import fetch_inputs

ROOT = Path(__file__).resolve().parents[2]
BCD, DXMT = 'bcd-games', 'dxmt'
PE = 'madeira-d3d12/src/pe/madeira_d3d12.c'
SUMS, DELTA, INDEX = 'SHA256SUMS', 'rdr2-runtime.diff', 'rdr2-runtime.json'
ASSETS = (SUMS, DELTA, INDEX)
# A release may use a merge commit. Only accept the reviewed bytes and
# changes from the specified parents. No branch tips are used at build time.
BASE = {BCD: '4441268cf4202ee3c38382567f2b51f1ef32bb21', DXMT: 'e7ec22603d0c480759bddfa77fa123d86fd319a5'}
REVIEWED = {
    BCD: 'd8aa897a7fa06f10f9c0da1dbc526d3bec0ef1a66b6dfaacc8fee870859cf5ff',
    DXMT: '7ac587e93fb717dda979ea52dca6035d90f90b7d7a9bcc6703c81c5bb550bd85',
}
FILES = {
    BCD: {
        'app/Madeira/AutoTuneRules.generated.swift', 'app/Madeira/BCDFrameRing.c',
        'app/Madeira/DeckRDRTranslator.h', 'app/Madeira/SteamOwnedLibrary.swift',
        'app/Madeira/WineProcessBridge.m', 'app/Madeira/Winios/DeckRDRFocus.h',
        'app/Madeira/Winios/Winios.m', 'build/ntdll-unix/loader_ios.c',
        'build/ntdll-unix/process_ios.c', 'build/ntdll-unix/virtual_ios.c',
        'build/tools/autotune_rules.py', PE, 'tests/host/check-dock-game-end.py',
        'tests/host/check-helper-memory.py', 'tests/host/check-session-end.py',
        'tests/host/check-swap-cap.py', 'tests/host/check-swap-coverage.py',
    },
    DXMT: {'src/winemetal/unix/DeckPipelineArchive.h', 'src/winemetal/unix/winemetal_unix.c'},
}
# The restored files include GLaDiOS changes, so their hashes differ from
# the repository blobs in the manifest. Cover both command recorder layouts.
RESTORED = {
    BCD: {
        '9bcea0434a4de94730a06602cd96c7f104b49807f6e4852b61a61b15cdd2614c':
            'ce9d6fe5e576f04fb2010c420eb34678d97b43a7e80732c2e120da6b6b1979a9',
        '9ce42ef5aae9e5138786adde2cd4327c0a01ae13b780c5f00f897f2974781a0c':
            '6bd1b70350d02177328ad6367e6ad50c962441be940a3d8fa80d34c443461028',
        '3c91085871de87b1f54c5bb5e6ea4ab0db4a2e6dc48a15efe277e502264eaff8':
            '9112912bd8dc31ae3d0da65dce94324a7df1eb59a7f3d7b66ce5be01765544c6',
        'e2c4060cb4ab2d81dd8b326b7f46605225498219926af53424d4f64c3efdfe67':
            'a8b97a03a3b54be61050ff6fd592b8a4d248099369211700613cbeb110d63bc6',
    },
    DXMT: {
        'a927d0aad2382e991668359dbacd8d180f71f386728c6659f7eb0e0224b3a27d':
            'f79e8af51ca956abd2efb400df71dca2745833f48c64834aef0d49e86e397f85',
    },
}


def require(valid, item):
    if not valid:
        raise ValueError(f'RDR2 构建输入不匹配，请核对依赖锁和发布文件。 Check RDR2 locks and assets ({item}).')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def locked(path=ROOT / 'deps.lock.json'):
    deps = json.loads(path.read_bytes())['dependencies']
    pair = {name: deps[name] for name in BASE}
    if not any('rdr2_runtime' in d or set(d['release_assets']).intersection((DELTA, INDEX)) for d in pair.values()):
        return {}
    for name, dep in pair.items():
        pin = dep.get('rdr2_runtime', {})
        hashes = pin.get('sha256', {})
        require(dep['repo'] == 'GeekerwanLab/' + name and dep['branch'] == 'gladios/main'
                and re.fullmatch(r'[a-f0-9]{40}', dep['commit'])
                and re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9._-]{0,100}', pin.get('tag', ''))
                and set(ASSETS).issubset(dep['release_assets']) and set(hashes) == set(ASSETS)
                and all(re.fullmatch(r'[a-f0-9]{64}', h) for h in hashes.values())
                and hashes[DELTA] == REVIEWED[name], name)
    return pair


def verify_release(name, dep, data):
    hashes = dep['rdr2_runtime']['sha256']
    for asset in ASSETS:
        require(digest(data[asset]) == hashes[asset], name + '/' + asset)
    require(hashes[DELTA] == REVIEWED[name], name)
    sums = {}
    for line in data[SUMS].decode('ascii').splitlines():
        match = re.fullmatch(r'([a-f0-9]{64}) [ *]([a-zA-Z0-9][a-zA-Z0-9_.+-]*)', line)
        require(match and match[2] not in sums, name + '/' + SUMS)
        sums[match[2]] = match[1]
    require(set(sums) == set(dep['release_assets']) - {SUMS}
            and all(sums[item] == hashes[item] for item in (INDEX, DELTA)), name + '/' + SUMS)
    files = {}
    for chunk in data[DELTA].decode().split('diff --git ')[1:]:
        match = re.match(r'a/(\S+) b/\1\n(?:new file mode 100644\n)?index ([0-9a-f]{40})\.\.([0-9a-f]{40})', chunk)
        require(match and match[1] not in files, name + '/' + DELTA)
        files[match[1]] = {'before': None if match[2] == '0' * 40 else match[2], 'after': match[3]}
    require(set(files) == FILES[name] and json.loads(data[INDEX]) == {
        'schema_version': 1, 'repo': 'GeekerwanLab/' + name, 'base': BASE[name],
        'commit': dep['commit'], 'files': files,
    }, name + '/' + INDEX)
    return sums


def cached(path, sha, url, offline, *, retry=None):
    if not offline and not path.exists() and not path.is_symlink():
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        fetch_inputs._fetch(path, sha, url=url, small_asset_retry=retry)
    require(path.is_file() and not path.is_symlink(), path.name)
    data = path.read_bytes()
    require(digest(data) == sha, path.name)
    return data


def public_asset(dep, filename, releases):
    # Use the same public release through the assets API on transport failure.
    # Never follow a metadata-supplied URL or pass account credentials to curl.
    repo, pin = dep['repo'], dep['rdr2_runtime']
    tag, sha = pin['tag'], pin['sha256'][filename]
    require(repo in ('GeekerwanLab/' + name for name in BASE) and filename in ASSETS, filename)
    base = f'https://api.github.com/repos/{repo}/releases/'
    url = base + 'tags/' + tag
    if url not in releases:
        try:
            info = json.loads(engine_download._request(url, {}))
        except (UnicodeDecodeError, json.JSONDecodeError):
            raise ValueError('发行信息无法解析。 Invalid GitHub release metadata.') from None
        require(isinstance(info, dict) and info.get('tag_name') == tag and info.get('draft') is False
                and isinstance(info.get('assets'), list), repo)
        releases[url] = info['assets']
    matches = [a for a in releases[url] if isinstance(a, dict) and a.get('name') == filename]
    require(len(matches) == 1, filename)
    asset = matches[0]
    require(type(asset.get('id')) is int and asset['id'] > 0 and asset.get('state') == 'uploaded'
            and type(asset.get('size')) is int and 0 < asset['size'] <= 512 * 1024
            and asset.get('digest') == 'sha256:' + sha, filename)
    data = engine_download._request(base + 'assets/' + str(asset['id']), {}, (0, asset['size'] - 1))
    require(len(data) == asset['size'] and digest(data) == sha, filename)
    return data


def resolve(cache, offline, pair):
    result, releases = {}, {}
    for name, dep in pair.items():
        pin = dep['rdr2_runtime']
        prefix = f"https://github.com/{dep['repo']}/releases/download/{pin['tag']}/"
        folder = cache / 'rdr2' / name / pin['sha256'][SUMS]
        data = {asset: cached(folder / asset, pin['sha256'][asset], prefix + asset, offline,
                              retry=partial(public_asset, dep, asset, releases)) for asset in ASSETS}
        verify_release(name, dep, data)
        result[name] = data[DELTA]
    return result


def fingerprint(root, name):
    entries = {}
    for rel in FILES[name]:
        path = root / rel
        require(path.resolve() == path and (not path.exists() or path.is_file()), rel)
        entries[rel] = digest(path.read_bytes()) if path.exists() else None
    return digest(json.dumps(entries, sort_keys=True).encode())


def install(native, env, deltas):
    if not deltas:
        return
    require(set(deltas) == set(BASE), 'bcd-games + dxmt')
    for name, delta in deltas.items():
        root = native if name == BCD else native / 'dxmt'
        expected = RESTORED[name].get(fingerprint(root, name))
        require(expected and digest(delta) == REVIEWED[name], name + ' input')
        opts = dict(input=delta, cwd=root, env=env, check=True)
        stat = subprocess.run(['git', 'apply', '--numstat', '-z'], stdout=subprocess.PIPE, **opts).stdout
        paths = [line.split(b'\t', 2)[-1].decode() for line in stat.split(b'\0') if line]
        require(sorted(paths) == sorted(FILES[name]), name + ' paths')
        command = ['git', 'apply', '--whitespace=error']
        if name == BCD:
            subprocess.run(command + ['--exclude=' + PE], **opts)
            # Wave 13 changes adjacent lines in res_Release. Only this PE
            # may use reduced context, with preimage and result checked.
            subprocess.run(command + ['--include=' + PE, '-C1'], **opts)
        else:
            subprocess.run(command, **opts)
        require(fingerprint(root, name) == expected, name + ' output')


def check_package(ipa):
    host = ipa.read('Payload/Madeira.app/Madeira')
    for marker in (b'[fex-host] mode=%c added=%u', b'[pool-recycle] image reclaim expanded',
                   b'comparison superseded by game start', b'[rdr2-fex] selected Steam translator',
                   b'adaptive-gpu-pressure', b'rdr2-visible-frames', b'MADEIRA_POOL_SPLIT_BUDGET'):
        require(marker in host, marker.decode())
    for name in ('d3d12.dll', 'madeira_d3d12.dll'):
        pe = ipa.read('Payload/Madeira.app/arm64ec-windows/' + name)
        for marker in (b'd3d12-air-index', b'd3d12-texture-heap-mb', b'spikes v2: us'):
            require(marker in pe, name + '/' + marker.decode())


def provenance(pair):
    # Persist the public release identity, never local checkout paths.
    return {name: {'commit': dep['commit'], 'tag': dep['rdr2_runtime']['tag'],
                   'sums': dep['rdr2_runtime']['sha256'][SUMS]} for name, dep in pair.items()}
