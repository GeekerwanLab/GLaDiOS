"""The device pipeline keeps inputs pinned and build results separate from publication."""
import contextlib
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/Build"))
import device
import engine_cache


class BuildInputTests(unittest.TestCase):
    def setUp(self):
        # These CLI cases use no release cache. Paired builds have separate
        # routing and release validation tests in test_rdr2_runtime.py.
        locked = patch.object(device.rdr2_runtime, 'locked', return_value={})
        locked.start()
        self.addCleanup(locked.stop)
        source = patch.object(device.wine_d3dx11, 'resolve')
        self.wine_source = source.start()
        self.addCleanup(source.stop)

    def test_cjk_font_default_download_cache_and_offline(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            font = root / device.EA_FONT
            with self.assertRaises(ValueError):
                device.resolve_font(root, True)
            def fetch(path, checksum, private, *, url):
                self.assertFalse(private)
                self.assertEqual(checksum, device.EA_FONT_SHA)
                self.assertIn('/notofonts/noto-cjk/Sans2.004/', url)
                path.write_bytes(b'font')
            with patch.object(device, "EA_FONT_SHA", hashlib.sha256(b"font").hexdigest()), \
                    patch.object(device.fetch_inputs, "_fetch", side_effect=fetch) as downloader:
                self.assertEqual(device.resolve_font(root, False), font)
                self.assertEqual(device.resolve_font(root, True), font)
                self.assertEqual(device.resolve_font(root, True, font), font)
                font.write_bytes(b'damaged')
                with self.assertRaises(ValueError):
                    device.resolve_font(root, False)
                self.assertEqual(downloader.call_count, 1)

    def test_ea_font_and_notice_are_pinned_together(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            app = root / "Madeira.app"
            license_file = app / "fonts-ja/LICENSE-NotoSansJP-OFL-1.1.txt"
            license_file.parent.mkdir(parents=True)
            font = root / "font.otf"
            font.write_bytes(b"font")
            license_file.write_bytes(b"license")
            target = app / "fonts-ea"
            with self.assertRaises(ValueError):
                device.stage_ea_font(app, font)
            with patch.object(device, "EA_FONT_SHA", hashlib.sha256(b"font").hexdigest()):
                with self.assertRaises(ValueError):
                    device.stage_ea_font(app, font)
                self.assertFalse(target.exists())
                with patch.object(device, "EA_FONT_LICENSE_SHA", hashlib.sha256(b"license").hexdigest()):
                    device.stage_ea_font(app, font)
            self.assertEqual((target / device.EA_FONT).read_bytes(), b"font")
            self.assertEqual((target / "OFL.txt").read_bytes(), b"license")
            self.assertIn("Adobe", (target / "NOTICE.txt").read_text())

    def test_prebuilt_runtime_matches_overlays(self):
        self.assertEqual(engine_cache.runtime_key(ROOT), engine_cache.RUNTIME_KEY)

    def test_runtime_key_tracks_only_frozen_inputs(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            runtime = root / 'Runtime'
            for name in ('Base/patches', 'Graphics/MetalFX'):
                (runtime / name).mkdir(parents=True)
            manifest = runtime / 'changes.json'
            manifest.write_text('{}')
            before = engine_cache.runtime_key(root)
            manifest.write_text(json.dumps({'app/Madeira/Controller.swift': {'after': '1'},
                                            'build/ntdll-unix/virtual_ios.c': {'after': '2'}}))
            self.assertEqual(before, engine_cache.runtime_key(root))
            manifest.write_text(json.dumps({'dxmt/src/library.cpp': {'after': '3'}}))
            self.assertNotEqual(before, engine_cache.runtime_key(root))
            manifest.write_text('{}')
            (runtime / 'Graphics/MetalFX/ngx.c').write_text('changed')
            self.assertNotEqual(before, engine_cache.runtime_key(root))

    def test_never_replace_outputs_or_use_reserved_tag(self):
        with tempfile.TemporaryDirectory() as folder, patch.object(device.fetch_inputs, 'resolve') as get:
            for args in (['--out', folder], ['--build', '../bad'], ['--build', 'iv'],
                         ['--frame-probe', '--windows-kit'], ['--pipeline-trial', '--windows-kit'],
                         ['--mac-steam-usb', '--windows-kit'],
                         ['--source-fex', folder, '--mac-steam-usb', '--windows-kit'],
                         ['--standard-fex', folder, '--mac-steam-usb', '--windows-kit'],
                         ['--source-fex', folder, '--template-fex'], ['--standard-fex', folder, '--template-fex'],
                         ['--fex-apple-tune'], ['--template-fex', '--fex-apple-tune'],
                         ['--fex-lto', '--template-fex'], ['--fex-lto', '--fex-apple-tune'],
                         ['--fex-lto', '--fex-link-lifetime', folder],
                         ['--fex-lto', '--standard-fex', folder], ['--fex-lto', '--source-fex', folder],
                         ['--fex-lto', '--research-fex', folder, '--variant', 'scalar'],
                         ['--fex-lto', '--variant', 'vector'],
                         ['--fex-wide-lto', '--fex-lto'], ['--fex-wide-lto', '--no-fex-lto'],
                         ['--fex-wide-lto', '--template-fex'], ['--fex-wide-lto', '--fex-apple-tune'],
                         ['--fex-wide-lto', '--fex-link-lifetime', folder],
                         ['--fex-wide-lto', '--standard-fex', folder], ['--fex-wide-lto', '--source-fex', folder],
                         ['--fex-wide-lto', '--research-fex', folder, '--variant', 'scalar'],
                         ['--fex-wide-lto', '--variant', 'vector'],
                         ['--fex-core-feedback', '--fex-apple-tune'],
                         ['--fex-core-feedback', '--template-fex'], ['--fex-core-feedback', '--fex-lto'],
                         ['--fex-core-feedback', '--fex-wide-lto'], ['--fex-core-feedback', '--no-fex-lto'],
                         ['--fex-core-feedback', '--fex-link-lifetime', folder],
                         ['--fex-core-feedback', '--source-fex', folder], ['--fex-core-feedback', '--standard-fex', folder],
                         ['--fex-core-feedback', '--research-fex', folder, '--variant', 'scalar'],
                         ['--fex-core-feedback', '--variant', 'vector'],
                         ['--no-fex-lto', '--fex-lto'], ['--no-fex-lto', '--template-fex'],
                         ['--no-fex-lto', '--fex-apple-tune'], ['--no-fex-lto', '--variant', 'vector'],
                         ['--no-fex-lto', '--fex-link-lifetime', folder],
                         ['--no-fex-lto', '--standard-fex', folder], ['--no-fex-lto', '--source-fex', folder],
                         ['--no-fex-lto', '--research-fex', folder, '--variant', 'scalar'],
                         ['--fex-link-lifetime'], ['--fex-link-lifetime', folder, '--template-fex'],
                         ['--fex-link-lifetime', folder, '--standard-fex', folder],
                         ['--fex-link-lifetime', folder, '--source-fex', folder],
                         ['--fex-link-lifetime', folder, '--fex-apple-tune'],
                         ['--fex-link-lifetime', folder, '--variant', 'scalar'],
                         ['--fex-link-lifetime', folder, '--research-fex', folder, '--variant', 'scalar'],
                         ['--source-fex', folder, '--fex-apple-tune'],
                         ['--research-fex', folder, '--variant', 'scalar', '--fex-apple-tune'],
                         ['--standard-fex', folder, '--fex-apple-tune=native'],
                         ['--research-fex', folder], ['--variant', 'scalar'],
                         ['--variant', 'scalar-rip', '--standard-fex', folder],
                         ['--research-fex', folder, '--variant', 'standard'],
                         ['--variant', 'vector'],
                         ['--variant', 'wow64-absolute'],
                         ['--variant', 'integer'], ['--variant', 'scalar-mask'],
                         ['--research-fex', folder, '--variant', 'scalar-mask-integer'],
                         ['--research-fex', folder, '--variant', 'integer', '--fex-apple-tune'],
                         ['--research-fex', folder, '--variant', 'scalar-mask', '--standard-fex', folder],
                         ['--research-fex', folder, '--variant', 'vector-rip'],
                         ['--research-fex', folder, '--variant', 'vector', '--standard-fex', folder],
                         ['--research-fex', folder, '--variant', 'wow64-absolute', '--template-fex'],
                         ['--research-fex', folder, '--variant', 'scalar', '--source-fex', folder],
                         ['--research-fex', folder, '--variant', 'scalar', '--standard-fex', folder],
                         ['--research-fex', folder, '--variant', 'scalar-rip', '--template-fex'],
                         ['--source-fex', folder, '--standard-fex', folder], ['--standard-fex']):
                with patch.object(sys, 'argv', ['device.py', *args]), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as stop:
                        device.main()
                    self.assertEqual(stop.exception.code, 2)
            get.assert_not_called()

    def test_fetch_only_avoids_build_tools(self):
        with patch.object(sys, 'argv', ['device.py', '--fetch-only', '--offline']), \
             patch.object(device.translator, 'SourceKit', wraps=device.translator.SourceKit) as kit, \
             patch.object(device, 'configure') as tools, patch.object(device, 'compile_host') as host, \
             patch.object(device, 'resolve_font') as font, \
             patch.object(device, 'run') as mac_run, \
             patch.object(device.kosmickrisp, 'resolve') as kk, \
             patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)) as get:
            device.main()
            kit.assert_not_called()
            get.assert_called_once_with(device.CACHE, True)
            self.wine_source.assert_called_once_with(device.CACHE, True)
            font.assert_called_once_with(device.CACHE, True, None)
            kk.assert_called_once_with(device.CACHE, True)
            mac_run.assert_called_once()
            tools.assert_not_called()
            host.assert_not_called()

    def test_default_optimizes_without_a_checkout_and_template_is_a_build_time_rollback(self):
        for flags, profile, recipe in (([], 'optimized-wow64-lto', device.translator.DefaultBuild),
                                       (['--no-fex-lto'], 'optimized', device.translator.ProfiledBuild),
                                       (['--fex-lto'], 'optimized-lto', device.translator.LTOBuild),
                                       (['--fex-wide-lto'], 'optimized-wide-lto', device.translator.WideLTOBuild),
                                       (['--fex-core-feedback'], 'optimized-core-feedback', device.translator.CoreFeedbackBuild),
                                       (['--template-fex'], None, None)):
            with self.subTest(flags=flags), tempfile.TemporaryDirectory() as tmp, contextlib.ExitStack() as stack:
                stack.enter_context(patch.object(sys, 'argv', ['device.py', '--offline', '--windows-kit',
                                                               '--out', str(Path(tmp) / 'build'), *flags]))
                for method in ('resolve_font', 'configure', 'compile_host', 'run'):
                    stack.enter_context(patch.object(device, method))
                stack.enter_context(patch.object(engine_cache, 'runtime_key', return_value=engine_cache.RUNTIME_KEY))
                stack.enter_context(patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)))
                stack.enter_context(patch.object(device.kosmickrisp, 'resolve'))
                assembly = stack.enter_context(patch.object(device, 'assemble'))
                device.main()
                plan = assembly.call_args.kwargs['source_fex']
                if profile:
                    self.assertIs(type(plan), recipe)
                    self.assertEqual(plan.profile, profile)
                else:
                    self.assertIsNone(plan)
                self.assertTrue(assembly.call_args.args[6])

    def test_downstream_builds_require_an_explicit_checkout(self):
        with patch.object(device, 'resolve_font'), patch.object(device, 'run'), \
             patch.object(device.kosmickrisp, 'resolve'), \
             patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)), \
             patch.object(device.translator, 'SourceKit') as kit:
            args = ['device.py', '--offline', '--fetch-only']
            with patch.object(sys, 'argv', [*args, '--template-fex']):
                device.main()
                kit.assert_not_called()
            with patch.object(sys, 'argv', [*args, '--fex-link-lifetime', 'checkout']), \
                 patch.object(device.translator, 'LinkLifetimeKit') as lifetime:
                device.main()
                kit.assert_not_called()
                lifetime.assert_called_once_with(Path('checkout'))
            with patch.object(sys, 'argv', [*args, '--source-fex', 'checkout']):
                device.main()
                kit.assert_called_once_with(Path('checkout'))
            for extra in ([], ['--fex-apple-tune']):
                kit.reset_mock()
                with patch.object(sys, 'argv', [*args, '--standard-fex', 'checkout', *extra]):
                    device.main()
                    kit.assert_called_once_with(Path('checkout'), standard=True, apple_tune=bool(extra))
            for variant in device.translator.research_variants():
                kit.reset_mock()
                with patch.object(sys, 'argv', [*args, '--research-fex', 'checkout', '--variant', variant]):
                    device.main()
                    kit.assert_called_once_with(Path('checkout'), research=variant)

    def test_mac_steam_usb_remains_independent_of_local_fex_selection(self):
        selections = [('--source-fex', {}), ('--standard-fex', {'standard': True, 'apple_tune': False}),
                      *(('--research-fex', {'research': name}) for name in device.translator.research_variants())]
        for flag, kwargs in selections:
            with self.subTest(flag=flag, options=kwargs), tempfile.TemporaryDirectory() as temp, contextlib.ExitStack() as stack:
                args = ['device.py', flag, 'checkout', '--offline', '--mac-steam-usb',
                        '--out', str(Path(temp) / 'result')]
                if 'research' in kwargs:
                    args.extend(['--variant', kwargs['research']])
                stack.enter_context(patch.object(sys, 'argv', args))
                for method in ('resolve_font', 'configure', 'compile_host'):
                    stack.enter_context(patch.object(device, method))
                stack.enter_context(patch.object(engine_cache, 'runtime_key', return_value=engine_cache.RUNTIME_KEY))
                stack.enter_context(patch.object(device.fetch_inputs, 'resolve', return_value=(1, 2, 3, 4, 5)))
                stack.enter_context(patch.object(device.kosmickrisp, 'resolve'))
                kit = stack.enter_context(patch.object(device.translator, 'SourceKit'))
                run = stack.enter_context(patch.object(device, 'run'))
                assemble = stack.enter_context(patch.object(device, 'assemble'))
                device.main()
                kit.assert_called_once_with(Path('checkout'), **kwargs)
                self.assertNotIn('--mac-steam-usb', run.call_args_list[0].args)
                self.assertIn('--mac-steam-usb', run.call_args_list[1].args)
                self.assertIs(assemble.call_args.kwargs['source_fex'], kit.return_value)
                self.assertFalse(assemble.call_args.args[6])
