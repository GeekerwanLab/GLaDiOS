# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Prepare literal configuration tables for the device, host checks, and offline preview."""
import re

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


def preview_settings(sample, live, library):
    """Share the device catalog projection without linking its configuration store."""
    def section(text, start, stop):
        a = text.index(start)
        return text[a:text.index(stop, a)]

    # The preview does not build Library.swift. Copy only the immutable key set
    # so both the visible rows and the in-memory reset respect Memory's scope.
    memory = section(library, 'enum RuntimeMemorySyncSettings {', '\n}')
    keys = section(memory, 'static let featuredKeys: Set<String> = [', ']') + ']'
    definition = section(live, 'class BCDAllSettingsLive:', '\n}')
    catalog = section(definition, '    let entries: [BCDConfigEntry]', '    @Published')
    convert = section(definition, '    private static func entry(_ option: ConfigOption)', '    func set(_ key:')
    catalog = catalog.replace('BCDAllSettingsLive.entry', 'BCDPreviewAllSettings.entry')
    catalog = catalog.replace('RuntimeMemorySyncSettings.featuredKeys', 'BCDPreviewAllSettings.featuredKeys')

    start = sample.index('    let entries: [BCDConfigEntry]', sample.index('class BCDPreviewAllSettings:'))
    end = sample.index('    @Published private(set) var values:', start)
    reset = 'values = values.filter { $0.key == "pool" }'
    if sample.count(reset) != 1:
        raise ValueError('Unexpected preview reset in BCDPreviewAllSettings')
    tail = sample[end:].replace(reset, 'values = values.filter { Self.featuredKeys.contains($0.key) }')
    return sample[:start] + '    private ' + keys + '\n' + catalog + convert + tail
