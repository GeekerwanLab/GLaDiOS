#!/usr/bin/env python3
"""Validate the local SwiftUI settings adapter against a restored engine."""
from pathlib import Path
import sys,subprocess,tempfile
ROOT=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'Tools/Build'))
from options import compile_options

def take(unit,pattern):
    s=unit.read_text()
    start=s.index(pattern)
    return s[start:s.index('\n}',start)+2]
base=Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as td:
    path=Path(td)
    records=path/'Records.swift'
    records.write_text('import Foundation\n'+take(base/'BCDSettingsCore.swift','enum BCDSettingsText {')+'\n'+
                       take(base/'BCDSettingsAll.swift','struct BCDConfigEntry:')+'\n'+
                       take(base/'BCDSettings.swift','struct BCDSettingsChoice:')+'\n')
    generated=base/'ConfigCatalog.generated.swift'
    compile_options(path,generated,preview='--partial' in sys.argv)
    binary=path/'options'
    flags = [] if '--partial' in sys.argv else ['-D', 'CHECK_FEX_OPTIONS']
    subprocess.run(['xcrun','swiftc','-O','-parse-as-library',*flags,base/'ConfigCatalog.swift',generated,
                    ROOT/'App/Integration/DeckFEXOptions.swift',ROOT/'App/Integration/DeckOptionGuide.swift',records,ROOT/'Tests/Runtime/OptionChecks.swift','-o',binary],check=True)
    subprocess.run([binary]+sys.argv[2:],check=True,cwd=path)

