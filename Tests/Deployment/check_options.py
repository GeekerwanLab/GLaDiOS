#!/usr/bin/env python3
"""Validate the local SwiftUI settings adapter against a restored engine."""
from pathlib import Path
import re
import sys,subprocess,tempfile

ROOT=Path(__file__).resolve().parents[2]
BATCH_SIZE = 16

# Match only literal rows from gen-config-catalog.py. Moving a Swift expression
# such as #function into a helper can change the value it produces.
COMMENT_LINES = re.compile(r'(?:(?://[^\r\n]*)?\n)*')
STRING = r'"(?:[^"\\\r\n]|\\["\\nrt])*"'
CHOICE = rf'\({STRING}, {STRING}\)'
GENERATED_ROW = re.compile(
    rf'        ConfigOption\(key: {STRING}, title: {STRING}, kind: \.(?:bool|int|text|choice), '
    rf'defaultValue: {STRING}, category: {STRING}, note: {STRING}, '
    rf'choices: \[(?:{CHOICE}(?:, {CHOICE})*)?\], sources: \[(?:{STRING}(?:, {STRING})*)?\]\),\n'
)


def batched_catalog(text):
    # A single 1,000+ element initializer is expensive for swiftc -O. Keep each
    # generated row intact, but give the optimizer small, independent functions.
    header = 'extension ConfigCatalog {\n'
    declaration = '    static let generated: [ConfigOption] = [\n'
    prefix, _, body = text.partition(header + declaration)
    entries, end, suffix = body.partition('    ]\n}\n')
    if not end or not COMMENT_LINES.fullmatch(prefix) or not COMMENT_LINES.fullmatch(suffix):
        return text
    rows = entries.splitlines(keepends=True)
    if len(rows) <= BATCH_SIZE or not all(GENERATED_ROW.fullmatch(row) for row in rows):
        return text

    functions = []
    calls = []
    for start in range(0, len(rows), BATCH_SIZE):
        name = f'batch{start}()'
        batch = ''.join(rows[start:start + BATCH_SIZE])
        functions.append(f'    private static func {name} -> [ConfigOption] {{ [\n{batch}    ] }}\n')
        calls.append(name)
    return (prefix + header + ''.join(functions) + declaration +
            '        ' + ', '.join(calls) + '\n    ].flatMap { $0 }\n}\n' + suffix)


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
    subprocess.run(['xcrun','swiftc','-O','-j','1','-num-threads','1','-parse-as-library',*flags,
                    base/'ConfigCatalog.swift',catalog,
                    ROOT/'App/Integration/DeckFEXOptions.swift',
                    ROOT/'App/Integration/DeckOptionGuide.swift',records,ROOT/'Tests/Runtime/OptionChecks.swift','-o',binary],check=True)
    subprocess.run([binary]+sys.argv[2:],check=True,cwd=path)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as td:
        check(Path(td))
