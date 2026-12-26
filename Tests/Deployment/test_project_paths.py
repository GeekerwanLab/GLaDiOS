# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise project path mappings without Xcode or a full source restore."""
import contextlib
import io
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / 'Tools/Build/project.py'
PROJECT = Path('app/Madeira.xcodeproj/project.pbxproj')
STOCK = {
    'rootObject': 'root',
    'objects': {
        'root': {'isa': 'PBXProject', 'mainGroup': 'main'},
        'main': {'isa': 'PBXGroup', 'children': []},
        'app': {'isa': 'PBXNativeTarget', 'name': 'Madeira',
                'buildConfigurationList': 'appConfigs', 'buildPhases': ['sources']},
        'sources': {'isa': 'PBXSourcesBuildPhase', 'files': []},
        'appConfigs': {'isa': 'XCConfigurationList', 'buildConfigurations': ['appConfig']},
        'appConfig': {'isa': 'XCBuildConfiguration', 'buildSettings': {}},
        'helper': {'isa': 'PBXNativeTarget', 'name': 'MadeiraJITHelper',
                   'buildConfigurationList': 'helperConfigs'},
        'helperConfigs': {'isa': 'XCConfigurationList', 'buildConfigurations': ['debug', 'release']},
        'debug': {'isa': 'XCBuildConfiguration', 'buildSettings': {}},
        'release': {'isa': 'XCBuildConfiguration', 'buildSettings': {}},
    },
}


class ProjectPathTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name).resolve()
        self.build = base / 'build root'
        self.build.mkdir()
        self.output = self.build / 'final source'
        repo = base / 'repo'
        self.script = repo / 'Tools/Build/project.py'
        self.script.parent.mkdir(parents=True)
        shutil.copyfile(SCRIPT, self.script)
        self.script.with_name('stores.py').write_text('def prune_project(objects): pass\n')
        files = ['Core/Shared.swift', 'Runtime/MacLab/DeckSession.swift', 'Runtime/MacLab/DeckTouch.swift',
                 'Runtime/Files/DeckCompression/DeckCompression.h', 'Runtime/Files/DeckCompression/module.modulemap']
        for part in files + [f'App/File{i}.swift' for i in range(6)]:
            (repo / part).parent.mkdir(parents=True, exist_ok=True)
            (repo / part).touch()

    def generate(self, native, **extra):
        target = native / PROJECT
        target.parent.mkdir(parents=True, exist_ok=True)
        if not target.exists():
            target.touch()
        env = dict(IDECK_NATIVE=str(native), IDECK_BUILD_ROOT=str(self.build), **extra)
        with patch.dict(os.environ, env, clear=True), contextlib.redirect_stdout(io.StringIO()), \
                patch('subprocess.check_output', return_value=json.dumps(STOCK).encode()):
            runpy.run_path(str(self.script))
        return target.read_bytes()

    def stage_project(self):
        with tempfile.TemporaryDirectory(dir=self.build) as stage:
            native = Path(stage) / 'native'
            self.generate(native, _IDECK_FINAL_NATIVE=str(self.output))
            self.assertFalse(self.output.exists())
            native.rename(self.output)
        return (self.output / PROJECT).read_bytes()

    def test_different_staging_paths_give_identical_projects(self):
        first = self.stage_project()
        self.output.rename(self.build / 'first copy')
        self.assertEqual(first, self.stage_project())

    def test_direct_rerun_keeps_moved_project_unchanged(self):
        data = self.stage_project()
        target = self.output / PROJECT
        os.utime(target, (100, 100))
        before = target.stat().st_mtime_ns
        self.assertEqual(self.generate(self.output), data)
        self.assertEqual(target.stat().st_mtime_ns, before)

    def test_direct_run_maps_native_separately_from_build_root(self):
        objects = plistlib.loads(self.generate(self.output))['objects']
        for key in ('debug', 'release'):
            self.assertEqual(objects[key]['buildSettings']['OTHER_SWIFT_FLAGS'],
                             ['$(inherited)', '-file-prefix-map', str(self.output) + '=/build'])
        prefix = str(self.build) + '=/build'
        self.assertEqual(objects['appConfig']['buildSettings']['OTHER_SWIFT_FLAGS'],
                         ['$(inherited)', '-file-prefix-map', prefix, '-debug-prefix-map', prefix])
        self.assertEqual(objects['appConfig']['buildSettings']['OTHER_CFLAGS'],
                         ['$(inherited)', '-ffile-prefix-map=' + prefix, '-fdebug-prefix-map=' + prefix])
