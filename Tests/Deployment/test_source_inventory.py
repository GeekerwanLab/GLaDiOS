# SPDX-License-Identifier: GPL-3.0-only
import hashlib
from pathlib import Path
import tempfile
import unittest

from Tools.Diagnostics.source_inventory import MATERIAL, evidence, inventory, sources


def fixture():
    return {"rootObject": "root", "objects": {
        "root": {"isa": "PBXProject", "mainGroup": "top"},
        "host": {"isa": "PBXNativeTarget", "name": "Madeira", "buildPhases": ["phase"]},
        "unrelated": {"isa": "PBXNativeTarget", "name": "Other", "buildPhases": ["unused"]},
        "phase": {"isa": "PBXSourcesBuildPhase", "files": ["a", "b", "a"]},
        "a": {"isa": "PBXBuildFile", "fileRef": "src"},
        "b": {"isa": "PBXBuildFile", "fileRef": "added"},
        "top": {"isa": "PBXGroup", "children": ["dir", "added", "unused"]},
        "dir": {"isa": "PBXGroup", "path": "Madeira", "sourceTree": "<group>", "children": ["src"]},
        "src": {"isa": "PBXFileReference", "path": "Rows.swift", "sourceTree": "<group>"},
        "added": {"isa": "PBXFileReference", "path": "GLaDiOS/App/More.swift", "sourceTree": "<group>"},
    }}


class SourceInventoryTests(unittest.TestCase):
    def test_only_actual_marker_counts(self):
        self.assertEqual(evidence(b"// Not " + MATERIAL.encode()), "未检出上述标记")
        self.assertEqual(evidence(b'struct BCDRow {}'), "未检出上述标记")
        self.assertEqual(evidence(b'// Modified by BCD (thebcd69)'), "BCD 修改标注")
        self.assertEqual(evidence(b'// Copyright 2026 thebcd69'), "作者或仓库标识")
        self.assertEqual(evidence(f'// Modified by BCD\n// {MATERIAL}'.encode()), "BCD Material")

    def test_target_paths_and_independent_comparison(self):
        with tempfile.TemporaryDirectory() as tmp:
            app, stock = Path(tmp) / "app", Path(tmp) / "base"
            added, upstream = sources(fixture())
            self.assertEqual(upstream.as_posix(), "Madeira/Rows.swift")
            self.assertEqual(added.as_posix(), "GLaDiOS/App/More.swift")
            for file in (app / upstream, app / added, stock / upstream):
                file.parent.mkdir(parents=True)
                file.write_text("// " + MATERIAL)
            rows = inventory(fixture(), app, stock)
            self.assertEqual(rows[1][1:3], ("BCD Material", "内容相同"))
            self.assertEqual(rows[0][1:3], ("BCD Material", "基线无同路径文件"))
            (app / upstream).write_bytes(b"new")
            row = inventory(fixture(), app, stock)[1]
            self.assertEqual(row[2:], ("内容已变更", hashlib.sha256(b"new").hexdigest()))

    def test_bad_group_graph_and_external_paths_fail_closed(self):
        for path in ("../outside", "/outside"):
            project = fixture()
            project["objects"]["src"]["path"] = path
            with self.assertRaises(ValueError):
                sources(project)
        project = fixture()
        project["objects"]["top"]["children"].remove("dir")
        project["objects"]["dir"]["children"].append("dir")
        with self.assertRaises(ValueError):
            sources(project)
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(ValueError):
            inventory(fixture(), Path(tmp))
