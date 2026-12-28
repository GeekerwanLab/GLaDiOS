#!/usr/bin/env python3
"""Capture each branch of the real setup view, with the offline preview only."""
import argparse
from contextlib import suppress
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
import uuid

PAGE_TIMEOUT = 20

PAGES = {
    'welcome': [], 'update': ['-DeckSetupSince', '1'], 'signing': ['-DeckNotDebuggable', 'YES'],
    'local': ['-DeckSetupPage', 'localdevvpn'], 'jit': ['-DeckSetupPage', 'jit'],
    'pair': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'in-app'],
    'paired': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'in-app', '-DeckPaired', 'YES'],
    'file': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'pairing-file'],
    'imported': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'pairing-file', '-DeckPaired', 'YES'],
    'external': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'stikdebug'],
    'shortcut': ['-DeckSetupPage', 'jit', '-DeckSetupPath', 'shortcut'],
    'steam': ['-DeckSetupPage', 'sign-in'], 'dock': ['-DeckSetupPage', 'dock-client'],
    'mono': ['-DeckSetupPage', 'wine-mono'], 'vc': ['-DeckSetupPage', 'vc-runtime'],
    'done': ['-DeckSetupPage', 'done'],
}


def sim(*args, timeout=60):
    return subprocess.check_output(['xcrun', 'simctl', *args], text=True, stderr=subprocess.PIPE,
                                   timeout=timeout).strip()


def settled(trace, token):
    # FocusWalk records unknown keys without pressing any buttons. A previous
    # launch can leave a completed trace, even for the very same page.
    try:
        report = json.loads(trace.read_bytes())
    except (FileNotFoundError, json.JSONDecodeError):
        return False
    return report.get('done') and any(step.get('key') == token for step in report.get('steps', []))


def capture(args, app, trace, checker, name, flags):
    token = f'brand-{name}-{uuid.uuid4().hex}'
    probe = checker.parent / (name + '.png')
    frame = None
    reason = 'waiting for this launch to settle'

    def remaining():
        seconds = deadline - time.monotonic()
        if seconds <= 0:
            raise TimeoutError(f'timed out after {PAGE_TIMEOUT}s: {reason}')
        return seconds

    try:
        sim('launch', '--terminate-running-process', args.device, app, '-AppleLanguages', f'({args.system_language})',
            '-AppleLocale', 'en_US' if args.system_language == 'en' else 'zh_CN', '-BCDOrientation', 'portrait', '-BCDTab', 'setup',
            '-DeckWalk', token, *flags)
        # simctl can spend most of a cold launch waiting for SpringBoard.
        # Allow the full rendering budget after the process has started.
        deadline = time.monotonic() + PAGE_TIMEOUT
        while not settled(trace, token):
            time.sleep(min(.2, remaining()))

        reason = 'waiting for the GLaDiOS mark'
        while True:
            sim('io', args.device, 'screenshot', probe, timeout=remaining())
            frame = probe
            check = subprocess.run([checker, args.app / 'GLaDiOSMark.png', probe.parent],
                                   capture_output=True, text=True, timeout=remaining())
            if check.returncode == 0:
                remaining()
                probe.replace(args.out / probe.name)
                return
            if check.returncode != 1 or not check.stdout.startswith('Missing or unexpected GLaDiOS mark'):
                raise RuntimeError(f'CheckMark exited {check.returncode}: {check.stderr or check.stdout}')
            reason = check.stdout.strip()
            # Keep the last complete frame outside the checker's *.png set.
            frame = probe.replace(probe.with_suffix('.last'))
            time.sleep(min(.2, remaining()))
    except (OSError, subprocess.SubprocessError, RuntimeError) as error:
        diagnostic = args.out / (name + '.last.png')
        if frame and frame.is_file():
            frame.replace(diagnostic)
        elif isinstance(error, TimeoutError):
            # No trace arrived. Take one best-effort diagnostic, never a sample.
            with suppress(OSError, subprocess.SubprocessError):
                sim('io', args.device, 'screenshot', diagnostic, timeout=2)
        raise RuntimeError(f'{name}: {error}') from error


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--device', required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument("--system-language", choices=("zh-Hans","en"), default="zh-Hans")
    args = parser.parse_args()
    info = plistlib.loads((args.app / 'Info.plist').read_bytes())
    app = info['CFBundleIdentifier']
    if app != 'local.ideck.preview' or info['CFBundleExecutable'] != 'GLaDiOSPreview':
        raise ValueError('Only the offline simulator preview is allowed')
    devices = json.loads(sim('list', 'devices', 'booted', '-j'))['devices']
    if not any(item['udid'] == args.device for group in devices.values() for item in group):
        raise ValueError('Choose one booted simulator')
    args.out.mkdir(parents=True, exist_ok=False)
    source = Path(__file__).resolve().parents[2] / 'Tools/Localization/CheckMark.swift'
    with tempfile.TemporaryDirectory(dir=args.out) as folder:
        checker = Path(folder) / 'CheckMark'
        subprocess.run(['xcrun', 'swiftc', '-O', source, '-o', checker], check=True, timeout=60)
        sim('install', args.device, args.app)
        data = Path(sim('get_app_container', args.device, app, 'data'))
        trace = data / 'Library/Caches/IDeckWalk.json'
        for name, flags in PAGES.items():
            capture(args, app, trace, checker, name, flags)
        subprocess.run([checker, args.app / 'GLaDiOSMark.png', args.out], check=True, timeout=60)


if __name__ == '__main__':
    main()
