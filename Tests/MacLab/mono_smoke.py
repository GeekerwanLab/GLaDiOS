"""Use only a temporary simulator and synthetic IL. No Steam client or game required."""
from __future__ import annotations
import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile


HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', type=Path, help='already built simulator runtime folder')
    parser.add_argument('--cache', default=Path.home() / 'Library/Caches/GeekerwanLab/iDeck/MacLab/archives', type=Path)
    args = parser.parse_args()
    sys.path.insert(0, str(HERE.parents[1] / 'Tools/MacLab'))
    import mono_build
    with tempfile.TemporaryDirectory(prefix='mono-smoke-') as temp:
        root = Path(temp)
        app = root / 'MonoSmoke.app'
        app.mkdir()
        if args.runtime:
            for group in ('Frameworks', 'MonoRuntime'):
                shutil.copytree(args.runtime / group, app / group)
        else:
            (app / 'Frameworks').mkdir()
            mono_build.build(args.cache, app, simulator=True)
        lib = app / 'Frameworks' / mono_build.ENGINE
        contents = subprocess.check_output(['xcrun', 'vtool', '-show-build', lib], text=True)
        if 'platform IOSSIMULATOR' not in contents:
            raise ValueError('Expected simulator runtime only')
        assembly = app / 'MonoRuntime' / 'Mini.dll'
        tool = 'ilasm-osx-arm64.11.0.1.nupkg'
        package = args.cache / tool
        if mono_build.sha(package) != mono_build.SOURCES[tool][1]:
            raise ValueError('IL assembler digest mismatch')
        exe = root / 'ilasm'
        with zipfile.ZipFile(package) as archive:
            exe.write_bytes(archive.read('runtimes/osx-arm64/native/ilasm'))
        exe.chmod(0o700)
        subprocess.run([exe, HERE / 'MonoDomain.il', '-dll', '-output=' + str(assembly)], check=True)
        name = 'MonoSmoke'
        bundle = 'local.gladios.smoke' + uuid.uuid4().hex
        props = dict(CFBundleExecutable=name, CFBundleIdentifier=bundle, CFBundleName=name,
                     CFBundlePackageType='APPL', CFBundleVersion='1', CFBundleShortVersionString='1.0',
                     MinimumOSVersion='18.0', LSRequiresIPhoneOS=True, UIDeviceFamily=[1, 2], UILaunchScreen={})
        (app / 'Info.plist').write_bytes(plistlib.dumps(props))
        subprocess.run(['xcrun','--sdk','iphonesimulator','clang','-target','arm64-apple-ios18.0-simulator',
                        '-fobjc-arc', '-framework','Foundation', '-framework','UIKit', '-Wl,-rpath,@executable_path/Frameworks',
                        HERE / 'MonoSmoke.m', lib, '-o', app / name], check=True)
        for item in (lib, app):
            subprocess.run(['codesign','--force','-s','-',item],check=True)
        def sim(*params):
            return subprocess.check_output(['xcrun','simctl', *params], text=True, timeout=180).strip()
        runtime = max((v for v in json.loads(sim('list','runtimes','--json'))['runtimes']
                       if v['isAvailable'] and v['name'].startswith('iOS ')),
                      key=lambda r: tuple(map(int,r['version'].split('.'))))
        device = sim('create', 'GLaDiOS Mono QA ' + uuid.uuid4().hex[:8],
                     'com.apple.CoreSimulator.SimDeviceType.iPhone-13-mini', runtime['identifier'])
        try:
            sim('boot',device)
            sim('bootstatus',device,'-b')
            sim('install',device,app)
            run = subprocess.run(['xcrun','simctl','launch','--console',device,bundle],
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=45, text=True)
            if 'PASS Unity Mono assembly resolution' not in run.stdout:
                raise RuntimeError('Mobile Mono smoke test failed: '+run.stdout[:180])
            print(next(line for line in run.stdout.splitlines() if line.startswith('PASS ')))
        finally:
            subprocess.run(['xcrun','simctl','shutdown',device],capture_output=True)
            sim('delete',device)


if __name__ == '__main__':
    main()
