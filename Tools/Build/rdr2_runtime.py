# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Verify the paired releases and apply their reviewed deltas to a restored BCD tree."""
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
REUSE_DELTA, REUSE_INDEX = 'dynamic-reuse.diff', 'dynamic-reuse.json'
PE_ARCHIVE = 'dxmt-pe-1023.zip'
# The reuse delta starts at gladios02, after the separate WineMetal changes.
REUSE_BASE = '473ea6c91d948a1d5c81382cdf9cee7af03f8245'
REUSE_REVIEWED = '85d55d846a40b30cb4dbc9545bb513eb96ff8ee27307c62424f843990b7f795c'
REUSE_FILES = {
    'src/d3d11/d3d11_buffer.cpp', 'src/dxmt/DeckDynamicReuse.hpp',
    'src/dxmt/dxmt_buffer.cpp', 'src/dxmt/dxmt_buffer.hpp',
    'src/dxmt/dxmt_command_queue.cpp', 'src/dxmt/dxmt_command_queue.hpp',
    'src/dxmt/dxmt_dynamic.cpp', 'src/dxmt/dxmt_dynamic.hpp', 'src/dxmt/dxmt_mem_census.cpp',
}
# A release may use a merge commit. Only accept the reviewed bytes and
# changes from the specified parents. No branch tips are used at build time.
BASE = {BCD: '4441268cf4202ee3c38382567f2b51f1ef32bb21', DXMT: 'e7ec22603d0c480759bddfa77fa123d86fd319a5'}
REVIEWED = {
    BCD: '813eac0ffac52b6ffe055586a180b909ca16a64bb815b266ea3462b5e2764f73',
    DXMT: '7ac587e93fb717dda979ea52dca6035d90f90b7d7a9bcc6703c81c5bb550bd85',
}
FILES = {
    BCD: {
        'app/Madeira/AutoTuneRules.generated.swift', 'app/Madeira/BCDFrameRing.c',
        'app/Madeira/DeckRDRTranslator.h', 'app/Madeira/SteamOwnedLibrary.swift',
        'app/Madeira/WineProcessBridge.m', 'app/Madeira/Winios/DeckRDRFocus.h',
        'app/Madeira/Winios/Winios.m', 'build/ntdll-unix/loader_ios.c',
        'build/ntdll-unix/process_ios.c', 'build/ntdll-unix/signal_arm64_ios.c',
        'build/ntdll-unix/virtual_ios.c', 'build/ntdll-unix/DeckHighVA.h',
        'build/ntdll-unix/DeckHighVAFault.h', 'build/ntdll-unix/DeckHighVAWine.h',
        'build/tools/autotune_rules.py', PE,
        'tests/host/HighVA.c', 'tests/host/HighVAFault.c', 'tests/host/HighVAWine.c',
        'tests/host/check-anon-store-flush.py', 'tests/host/check-dock-game-end.py',
        'tests/host/check-helper-memory.py', 'tests/host/check-high-va.py',
        'tests/host/HOI4Mach.c', 'tests/host/HOI4Mock.h', 'tests/host/HOI4Owner.c',
        'tests/host/HOI4Random.c', 'tests/host/HOI4Scan.c', 'tests/host/HOI4Trial.c',
        'tests/host/check-hoi4-recent.py', 'tests/host/check-pool-placement.py',
        'tests/host/check-pool-carve-merge.py', 'tests/host/check-pool-code-exit.py',
        'tests/host/check-pool-code-policy.py', 'tests/host/check-pool-startup-budget.py',
        'tests/host/check-rdr2-service-env.py', 'tests/host/check-sc-cef-gate.py',
        'tests/host/check-sc-helper-binary.py', 'tests/host/check-sc-ipc-split.py',
        'tests/host/check-sc-render-loop.py', 'tests/host/check-self-write.py',
        'tests/host/check-session-end.py',
        'tests/host/check-swap-cap.py', 'tests/host/check-swap-coverage.py',
    },
    DXMT: {'src/winemetal/unix/DeckPipelineArchive.h', 'src/winemetal/unix/winemetal_unix.c'},
}
# The restored files include GLaDiOS changes, so their hashes differ from
# the repository blobs in the manifest. Cover both command recorder layouts.
RESTORED = {
    BCD: {
        '79ce6d53a15128bbad98c281d275cb5d15561072a6593d685f28bc576846ed33':
            '2f2619ffdf8f63fb2c593685103860edcd6528b7b3316cc354f38000bf614b0d',
        'e75ccbf9e354996bf36b741202f150e734dd5f8f0ad09735ec3a86e24a24e943':
            '0a5be12e24c24091f70657f2a01f508930ff5df4b50f6de49726b783850c1cbf',
    },
    DXMT: {
        'a927d0aad2382e991668359dbacd8d180f71f386728c6659f7eb0e0224b3a27d':
            'f79e8af51ca956abd2efb400df71dca2745833f48c64834aef0d49e86e397f85',
    },
}


def require(valid, item):
    if not valid:
        raise ValueError(f'运行时构建输入不匹配，请核对依赖锁和发布文件。 Check dependency locks and release assets ({item}).')


def digest(data):
    return hashlib.sha256(data).hexdigest()


def source_assets(name):
    # Only pinning needs the prebuilts. Normal builds recompile the DLLs from source.
    return ASSETS + (REUSE_DELTA, REUSE_INDEX) if name == DXMT else ASSETS


def locked(path=ROOT / 'deps.lock.json'):
    deps = json.loads(path.read_bytes())['dependencies']
    pair = {name: deps[name] for name in BASE}
    markers = {DELTA, INDEX, REUSE_DELTA, REUSE_INDEX, PE_ARCHIVE}
    if not any('rdr2_runtime' in d or markers.intersection(d['release_assets']) for d in pair.values()):
        return {}
    for name, dep in pair.items():
        pin = dep.get('rdr2_runtime', {})
        hashes = pin.get('sha256', {})
        assets = set(source_assets(name))
        require(dep['repo'] == 'GeekerwanLab/' + name and dep['branch'] == 'gladios/main'
                and re.fullmatch(r'[a-f0-9]{40}', dep['commit'])
                and re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9._-]{0,100}', pin.get('tag', ''))
                and assets.issubset(dep['release_assets']) and set(hashes) == assets
                and all(re.fullmatch(r'[a-f0-9]{64}', h) for h in hashes.values())
                and hashes[DELTA] == REVIEWED[name], name)
        if name == DXMT:
            require(PE_ARCHIVE in dep['release_assets'] and hashes[REUSE_DELTA] == REUSE_REVIEWED, REUSE_DELTA)
    return pair


def verify_release(name, dep, data):
    hashes = dep['rdr2_runtime']['sha256']
    assets = source_assets(name)
    require(set(assets) == set(hashes) and hashes.keys() <= data.keys(), name + ' source assets')
    for asset in assets:
        require(digest(data[asset]) == hashes[asset], name + '/' + asset)
    require(hashes[DELTA] == REVIEWED[name], name)
    sums = {}
    for line in data[SUMS].decode('ascii').splitlines():
        match = re.fullmatch(r'([a-f0-9]{64}) [ *]([a-zA-Z0-9][a-zA-Z0-9_.+-]*)', line)
        require(match and match[2] not in sums, name + '/' + SUMS)
        sums[match[2]] = match[1]
    require(set(sums) == set(dep['release_assets']) - {SUMS}
            and all(sums.get(item) == hashes[item] for item in assets if item != SUMS), name + '/' + SUMS)
    verify_delta(name, dep['commit'], data[DELTA], data[INDEX], BASE[name], FILES[name])
    if name == DXMT:
        require(hashes[REUSE_DELTA] == REUSE_REVIEWED and PE_ARCHIVE in sums, REUSE_DELTA)
        verify_delta(name, dep['commit'], data[REUSE_DELTA], data[REUSE_INDEX], REUSE_BASE, REUSE_FILES)
    return sums


def verify_delta(name, commit, delta, index, base, paths):
    files = {}
    for chunk in delta.decode().split('diff --git ')[1:]:
        match = re.match(r'a/(\S+) b/\1\n(?:new file mode 100644\n)?index ([0-9a-f]{40})\.\.([0-9a-f]{40})', chunk)
        require(match and match[1] not in files, name + ' diff')
        files[match[1]] = {'before': None if match[2] == '0' * 40 else match[2], 'after': match[3]}
    require(set(files) == paths and json.loads(index) == {
        'schema_version': 1, 'repo': 'GeekerwanLab/' + name, 'base': base,
        'commit': commit, 'files': files,
    }, name + ' manifest ' + base[:8])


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
    require(any(repo == 'GeekerwanLab/' + name and filename in source_assets(name) for name in BASE), filename)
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
                              retry=partial(public_asset, dep, asset, releases)) for asset in source_assets(name)}
        verify_release(name, dep, data)
        result[name] = data
    return result


def fingerprint(root, name):
    entries = {}
    for rel in FILES[name]:
        path = root / rel
        require(path.resolve() == path and (not path.exists() or path.is_file()), rel)
        entries[rel] = digest(path.read_bytes()) if path.exists() else None
    return digest(json.dumps(entries, sort_keys=True).encode())


def install_reuse(root, env, data):
    # Unlike the WineMetal overlay, all nine files match the upstream Git blobs.
    delta = data[REUSE_DELTA]
    files = json.loads(data[REUSE_INDEX])['files']
    require(digest(delta) == REUSE_REVIEWED and set(files) == REUSE_FILES, REUSE_DELTA)

    def check(stage):
        for rel, ids in files.items():
            path = root / rel
            require(path.resolve() == path and (not path.exists() or path.is_file()), rel)
            blob = None
            if path.exists():
                raw = path.read_bytes()
                blob = hashlib.sha1(f'blob {len(raw)}\0'.encode() + raw).hexdigest()
            require(blob == ids[stage], f'{rel} {stage}')

    check('before')
    command = ['git', 'apply', '-p1', '--whitespace=error']
    subprocess.run(command + ['--check'], input=delta, cwd=root, env=env, check=True)
    subprocess.run(command, input=delta, cwd=root, env=env, check=True)
    check('after')


def install(native, env, releases):
    if not releases:
        return
    require(set(releases) == set(BASE), 'bcd-games + dxmt')
    for name, data in releases.items():
        delta = data[DELTA]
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
    install_reuse(native / 'dxmt', env, releases[DXMT])


def check_package(ipa):
    host = ipa.read('Payload/Madeira.app/Madeira')
    for marker in (b'[fex-host] mode=%c added=%u steam=%s', b'appmanifest_3240220.acf',
                   b'GTA V Enhanced CEF uses the code budget', b'608 MiB upper run',
                   b'MADEIRA_HOI4_RECENT', b'[hoi4-va] size=',
                   b'[pool-recycle] image reclaim expanded',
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
