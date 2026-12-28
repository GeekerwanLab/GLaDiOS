#!/usr/bin/env python3
"""Validate the local SwiftUI settings adapter against a restored engine."""
from pathlib import Path
import sys,subprocess,tempfile

ROOT=Path(__file__).resolve().parents[2]
if not __package__:
    sys.path.insert(0, str(ROOT))
from Tools.Build.option_catalog import BATCH_SIZE, batched_catalog


def catalog_for_check(generated, directory):
    # Match the generator's LF layout without normalizing an unfamiliar file.
    original = generated.read_bytes().decode('utf-8')
    batched = batched_catalog(original)
    if batched == original:
        return generated
    copy = directory / generated.name
    copy.write_bytes(batched.encode('utf-8'))
    return copy


def take(unit,pattern):
    s=unit.read_text()
    start=s.index(pattern)
    return s[start:s.index('\n}',start)+2]


def check(path):
    sys.path.insert(0, str(ROOT / 'Tools/Build'))
    from options import compile_options

    base=Path(sys.argv[1]).resolve()
    records=path/'Records.swift'
    records.write_text('import Foundation\n'+take(base/'BCDSettingsCore.swift','enum BCDSettingsText {')+'\n'+
                       take(base/'BCDSettingsAll.swift','struct BCDConfigEntry:')+'\n'+
                       take(base/'BCDSettings.swift','struct BCDSettingsChoice:')+'\n')
    generated=base/'ConfigCatalog.generated.swift'
    compile_options(path,generated,preview='--partial' in sys.argv)
    catalog = catalog_for_check(generated, path)
    binary=path/'options'
    flags = [] if '--partial' in sys.argv else ['-D', 'CHECK_FEX_OPTIONS']
    subprocess.run(['xcrun','swiftc','-O','-j','1','-num-threads','1','-parse-as-library',ROOT/'Core/DeckLanguage.swift',*flags,
                    base/'ConfigCatalog.swift',catalog,
                    ROOT/'App/Integration/DeckFEXOptions.swift',
                    ROOT/'App/Integration/DeckOptionGuide.swift',records,ROOT/'Tests/Runtime/OptionChecks.swift','-o',binary],check=True)
    subprocess.run([binary,"-GLaDiOS.interfaceLanguage","zh-Hans"]+sys.argv[2:],check=True,cwd=path)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as td:
        check(Path(td))
