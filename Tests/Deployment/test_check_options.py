# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
from pathlib import Path
import re
import tempfile
import unittest

from Tests.Deployment.check_options import BATCH_SIZE, batched_catalog, catalog_for_check


class OptionCatalogTests(unittest.TestCase):
    prefix = '// Generated\nextension ConfigCatalog {\n'
    declaration = '    static let generated: [ConfigOption] = [\n'
    suffix = '}\n// End\n'

    def catalog(self, rows):
        return self.prefix + self.declaration + ''.join(rows) + '    ]\n' + self.suffix

    def rows(self):
        return [
            f'        ConfigOption(key: "{i}", title: "中\\"文", kind: .choice, defaultValue: "a", '
            'category: "A", note: "", choices: [("a", "],")], sources: ["x"]),\n'
            for i in range(2 * BATCH_SIZE + 1)
        ]

    def test_batches_preserve_complete_rows_and_call_order(self):
        rows = self.rows()
        for count, batches in ((2 * BATCH_SIZE, 2), (2 * BATCH_SIZE + 1, 3)):
            with self.subTest(count=count):
                result = batched_catalog(self.catalog(rows[:count]))
                self.assertTrue(result.startswith(self.prefix))
                self.assertTrue(result.endswith(self.suffix))
                functions, calls = result.split(self.declaration)
                names = re.findall(r'private static func (\w+\(\))', functions)
                self.assertEqual(len(names), batches)
                self.assertEqual(re.findall(r'\w+\(\)', calls), names)
                self.assertEqual([line for line in functions.splitlines(keepends=True)
                                  if 'ConfigOption(key:' in line], rows[:count])

    def test_small_and_unfamiliar_catalogs_compile_unchanged(self):
        row = self.rows()[0]
        small = self.catalog([row] * BATCH_SIZE)
        large = self.catalog([row] * (BATCH_SIZE + 1))
        for text in (small, large.replace(row, '// new layout\n' + row, 1),
                     large.replace('    ]\n', ''), large.replace('static let', 'static var')):
            with self.subTest(text=text):
                self.assertEqual(batched_catalog(text), text)

    def test_swift_expressions_and_extra_code_are_not_moved(self):
        rows = self.rows()
        for expression in ('#function', '#file', '#fileID', '#filePath', 'String(#line)',
                           'String(#column)', r'"value \(#function)"', 'makeTitle()'):
            with self.subTest(expression=expression):
                changed = rows[-1].replace(r'"中\"文"', expression)
                self.assertNotEqual(changed, rows[-1])
                text = self.catalog(rows[:-1] + [changed])
                self.assertEqual(batched_catalog(text), text)
        text = self.catalog(rows) + 'let location = #filePath\n'
        self.assertEqual(batched_catalog(text), text)

    def test_only_known_lf_catalogs_use_a_temporary_copy(self):
        rows = self.rows()
        large = self.catalog(rows)
        unknown = large.replace('static let', 'static var')
        with tempfile.TemporaryDirectory() as td:
            source = Path(td) / 'ConfigCatalog.generated.swift'
            scratch = Path(td) / 'check'
            scratch.mkdir()
            for text in (self.catalog(rows[:BATCH_SIZE]), unknown, unknown.replace('\n', '\r\n'),
                         large.replace('\n', '\r\n')):
                with self.subTest(size=len(text)):
                    source.write_bytes(text.encode())
                    self.assertEqual(catalog_for_check(source, scratch), source)
                    self.assertEqual(source.read_bytes(), text.encode())
                    self.assertFalse((scratch / source.name).exists())
            source.write_bytes(large.encode())
            copy = catalog_for_check(source, scratch)
            self.assertEqual(copy, scratch / source.name)
            self.assertEqual(copy.read_bytes(), batched_catalog(large).encode())
            self.assertEqual(source.read_bytes(), large.encode())
