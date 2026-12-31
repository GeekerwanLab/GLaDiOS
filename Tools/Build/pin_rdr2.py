#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""校验两个依赖发布目录，生成候选锁。 Verify both releases and write a new lock candidate."""
import argparse
import json
from pathlib import Path

if __package__:
    from . import rdr2_runtime as runtime
else:
    import rdr2_runtime as runtime


def prepare(lock, assets, refs):
    for name, (tag, commit) in refs.items():
        dep = lock['dependencies'][name]
        directory = assets / name
        inputs = runtime.source_assets(name)
        required = (*inputs, runtime.PE_ARCHIVE) if name == runtime.DXMT else inputs
        for item in required:
            if item not in dep['release_assets']:
                dep['release_assets'].append(item)
        for path in dep['release_assets']:
            runtime.require(Path(path).name == path and (directory / path).is_file()
                            and not (directory / path).is_symlink(), path)
        data = {p: (directory / p).read_bytes() for p in inputs}
        dep['commit'] = commit
        dep['rdr2_runtime'] = {'tag': tag, 'sha256': {p: runtime.digest(raw) for p, raw in data.items()}}
        sums = runtime.verify_release(name, dep, data)
        for path, sha in sums.items():
            runtime.fetch_inputs._verify(directory / path, sha)
    return lock


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('assets', type=Path, help='发布文件根目录，包含 bcd-games 和 dxmt。 Parent of both release folders.')
    for key in ('bcd', 'dxmt'):
        parser.add_argument('--' + key, required=True, nargs=2, metavar=('TAG', 'COMMIT'))
    parser.add_argument('--output', type=Path, required=True, help='新的候选文件。 New file only.')
    args = parser.parse_args()
    lock = json.loads((runtime.ROOT / 'deps.lock.json').read_bytes())
    prepare(lock, args.assets, {runtime.BCD: args.bcd, runtime.DXMT: args.dxmt})
    with args.output.open('x') as out:
        json.dump(lock, out, ensure_ascii=False, indent=2)
        out.write('\n')
    try:
        runtime.locked(args.output)
    except Exception:
        args.output.unlink()
        raise


if __name__ == '__main__':
    main()
