#!/usr/bin/env python3
"""Capture each branch of the real setup view, with the offline preview only."""
import argparse
import json
from pathlib import Path
import plistlib
import subprocess
import time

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


def sim(*args):
    return subprocess.check_output(['xcrun', 'simctl', *args], text=True, stderr=subprocess.PIPE,
                                   timeout=60).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--device', required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    info = plistlib.loads((args.app / 'Info.plist').read_bytes())
    app = info['CFBundleIdentifier']
    if app != 'local.ideck.preview' or info['CFBundleExecutable'] != 'GLaDiOSPreview':
        raise ValueError('Only the offline simulator preview is allowed')
    devices = json.loads(sim('list', 'devices', 'booted', '-j'))['devices']
    if not any(item['udid'] == args.device for group in devices.values() for item in group):
        raise ValueError('Choose one booted simulator')
    args.out.mkdir(parents=True, exist_ok=False)
    sim('install', args.device, args.app)
    for name, flags in PAGES.items():
        sim('launch', '--terminate-running-process', args.device, app, '-AppleLanguages', '(zh-Hans)',
            '-AppleLocale', 'zh_CN', '-BCDOrientation', 'portrait', '-BCDTab', 'setup', *flags)
        time.sleep(1.6)
        sim('io', args.device, 'screenshot', args.out / (name + '.png'))
    checker = Path(__file__).resolve().parents[2] / 'Tools/Localization/CheckMark.swift'
    subprocess.run(['xcrun', 'swift', checker, args.app / 'GLaDiOSMark.png', args.out], check=True)


if __name__ == '__main__':
    main()
