#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Check the restored Xcode target, not just storefront visibility."""
import plistlib
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
app = root/'app/Madeira'
objects = plistlib.loads((root/'app/Madeira.xcodeproj/project.pbxproj').read_bytes())['objects']
target = next(v for v in objects.values() if v['isa'] == 'PBXNativeTarget' and v['name'] == 'Madeira')
phase = next(objects[k] for k in target['buildPhases'] if objects[k]['isa'] == 'PBXSourcesBuildPhase')
paths = [objects[objects[k]['fileRef']]['path'] for k in phase['files']]
assert not (app/'SwiftItch').exists() and not (app/'BCDItch').exists()
assert not any(p.startswith(('SwiftItch/', 'BCDItch/')) for p in paths)
assert 'SwiftItch' not in (app/'Madeira-Bridging-Header.h').read_text()
assert 'env.BCD_ITCH' not in (app/'ConfigCatalog.generated.swift').read_text()
assert '"itch",' in (app/'BCDDriveFolderCleaner.swift').read_text(), 'Legacy files must stay protected'
assert paths.count('BCDMods/DeckModArchive.swift') == 1
for name in ('BCDModImport', 'BCDAspectRatioInstaller'):
    source = (app/'BCDMods'/(name+'.swift')).read_text()
    assert 'DeckModArchive.entries(' in source and 'DeckModArchive.unpack(' in source
for tree in (app, root/'app/GLaDiOS'):
    for source in tree.rglob('*.swift'):
        match = re.search(r'(?i:itch\.io)|\bItch(?:API|Library|Archive|Install)\b|\bBCD\w*Itch[A-Z]\w*|\.itch\b',
                          source.read_text())
        assert not match, (source.name, match.group())
print('Store removal, retained mod archive and legacy folder protection passed')
