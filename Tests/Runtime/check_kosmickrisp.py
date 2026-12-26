"""Run the Metal archive test from cached sources without compiling LLVM or installing an app."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'Tools/Build'))
import fetch_inputs
import kosmickrisp as kk


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cache', type=Path, default=fetch_inputs.CACHE)
    args = parser.parse_args()
    inputs = kk.resolve(args.cache, offline=True) / 'inputs'
    with tempfile.TemporaryDirectory(prefix='ideck-kk-test-') as tmp:
        work = Path(tmp).resolve()
        native = kk.stock_recipes(args.cache.resolve(), work, offline=True)
        python = kk.input_paths(inputs)['python']
        subprocess.run(['/usr/bin/tar', '-xzf', python, '-C', work], check=True)
        source = kk.prepare_mesa(native, inputs, work)
        exe = work / 'test'
        subprocess.run(['xcrun', '--sdk', 'macosx', 'clang', '-std=c11', '-fblocks',
                        '-fno-objc-arc', '-O2', '-arch', 'arm64', '-mmacosx-version-min=26.0',
                        '-Werror', '-Wno-deprecated-declarations', '-I', source / 'src/kosmickrisp/bridge',
                        Path(__file__).with_name('KosmicKrisp.m').resolve(), '-framework', 'Metal',
                        '-framework', 'Foundation', '-o', exe], check=True)
        subprocess.run([exe, work / 'chunks'], check=True)


if __name__ == '__main__':
    main()
