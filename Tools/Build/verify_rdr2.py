#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""验收标准 RDR2 安装包。 Check the default build against both dependency releases."""
import argparse
from pathlib import Path
import re
import zipfile
import rdr2_fex
import rdr2_runtime as runtime
import translator
import universal


def verify(path, cache, offline, *, no_fex_lto=False):
    pair = runtime.locked()
    runtime.require(pair, 'deps.lock.json')
    runtime.resolve(cache, offline, pair)
    kit = rdr2_fex.resolve(cache, offline)
    primary = translator.ProfiledBuild() if no_fex_lto else translator.DefaultBuild()
    sums = (path.parent / runtime.SUMS).read_text().splitlines()
    hits = [row[:64] for row in sums if row[64:] == '  ' + path.name]
    runtime.require(len(hits) == 1 and re.fullmatch('[0-9a-f]{64}', hits[0]), path.name)
    info, _, _ = universal.inspect_universal(path, hits[0])
    runtime.require(info.get('GLaDiOSRDR2Runtime') == runtime.provenance(pair), 'runtime')
    for prefix, plan in (('GLaDiOSFEX', primary), ('GLaDiOSRDR2FEX', kit)):
        runtime.require(info.get(prefix + 'Profile') == plan.profile
                        and info.get(prefix + 'Series') == plan.series_sha256, prefix)
    with zipfile.ZipFile(path) as ipa:
        runtime.check_package(ipa)
        rdr2_fex.check_package(ipa, True)
        for kind, modules in translator.MODULES.items():
            for name in modules:
                data = ipa.read('Payload/Madeira.app/' + name)
                runtime.require(runtime.digest(data) == primary.targets[kind]['module'], name)
    print('RDR2 安装包核验通过。 Verified RDR2 package', info['IDeckBuild'], hits[0])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('--cache', type=Path, default=runtime.fetch_inputs.CACHE)
    parser.add_argument('--offline', action='store_true', help='仅从缓存读取依赖。 Use cached releases only.')
    parser.add_argument('--no-fex-lto', action='store_true',
                        help='校验关闭链接优化的配套包。 Expect the profiled build without LTO.')
    args = parser.parse_args()
    verify(args.ipa, args.cache, args.offline, no_fex_lto=args.no_fex_lto)
