# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Rebuild the known 1023 Steam translator without changing other games."""
import io
import json
from pathlib import Path
import shutil
import tarfile
import tempfile

if __package__:
    from . import translator
    from .rdr2_runtime import cached, digest, require
else:
    import translator
    from rdr2_runtime import cached, digest, require

REVISION = '8d3687360b9be21bacbf3a4d67540bf1d2c14d27'
ARCHIVE = '46b78e3759989e74458dddc2f14575151a769bcfe64afc3a69c8e5013a3b7b14'
SERIES = '674c283d4e82a92dda8652f50f4e1b5b7f25f42df796abf13f1ecc65cdf1084c'
MODULES = {
    'arm64ec-windows/xtajit64.dll': 'd07e1d75c5f30263a7e9828859424edaf51118cce9c98d2b827ffaf3b35692b3',
    'arm64ec-windows/xtajit64-avx.dll': 'd07e1d75c5f30263a7e9828859424edaf51118cce9c98d2b827ffaf3b35692b3',
    'aarch64-windows/xtajit.dll': '9d659b162bdceaf2e12c893b5e47db92b6df8429f6009fec71a2a621bd62798a',
}


def resolve(cache, offline):
    url = 'https://codeload.github.com/Yunfei-Geekerwan/GLaDiOS-fex/tar.gz/' + REVISION
    data = cached(cache / 'rdr2' / f'GLaDiOS-fex-{REVISION}.tar.gz', ARCHIVE, url, offline)
    # The archive supplies data only. Never run a bundled tool or unpack an
    # entire checkout. The manifest is checked before using any filenames.
    with tempfile.TemporaryDirectory() as tmp, tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as source:
        def read(name, sha):
            require(name and not Path(name).is_absolute() and '..' not in Path(name).parts, name)
            member = source.getmember(f'GLaDiOS-fex-{REVISION}/GLaDiOS/1023/' + name)
            require(member.isreg() and 0 < member.size <= 20_000_000, name)
            content = source.extractfile(member).read()
            require(len(content) == member.size and digest(content) == sha, name)
            dest = Path(tmp) / 'GLaDiOS/1023' / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            with dest.open('xb') as out:
                out.write(content)
            return content

        series = json.loads(read('series.json', SERIES))
        for name, sha in series['sha256'].items():
            read(name, sha)
        return translator.SourceKit(Path(tmp))


def stage(work, app, cache, kit):
    # Both builds must see pristine reference modules for their ABI checks.
    extra = app / 'RDR2FEX'
    extra.mkdir()
    for module in MODULES:
        target = extra / module
        target.parent.mkdir(exist_ok=True)
        shutil.copyfile(app / module, target)
    products = translator.stage(work, extra, cache, kit, secondary=True)
    require(products == MODULES and kit.series_sha256 == SERIES, 'FEX PE')
    return {'RDR2FEX/' + name: sha for name, sha in products.items()}


def check_package(ipa, enabled):
    prefix = 'Payload/Madeira.app/'
    paths = [p[len(prefix):] for p in ipa.namelist() if p.startswith(prefix + 'RDR2FEX/') and not p.endswith('/')]
    expected = ['RDR2FEX/' + p for p in MODULES] if enabled else []
    require(sorted(paths) == sorted(expected), 'RDR2FEX')
    if enabled:
        for path, sha in MODULES.items():
            require(digest(ipa.read(prefix + 'RDR2FEX/' + path)) == sha, path)
