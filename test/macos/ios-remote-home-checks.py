#!/usr/bin/env python3
"""Verify remote-only iOS source ownership and optional built application contents."""
import argparse
from pathlib import Path
import plistlib
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path)
    args = parser.parse_args()
    project = (ROOT / 'macos/Ghostty.xcodeproj/project.pbxproj').read_text()
    entry = (ROOT / 'macos/Sources/App/iOS/iOSApp.swift').read_text()
    assert 'IonLocalCommands' not in project and 'D1100000000000000000000' not in project
    assert 'ION_LOCAL_VALIDATION' not in entry and 'MobileLocal' not in entry
    assert 'Ghostty.Terminal()' not in entry
    surface = (ROOT / 'macos/Sources/Ghostty/Surface View/SurfaceView_UIKit.swift').read_text()
    assert '/bin/zsh' not in surface and 'Ion Simulator' not in surface
    assert not (ROOT / 'macos/Packages/IonLocalCommands').exists()
    for name in ['MobileLocalRuntime.swift', 'MobileLocalTerminal.swift', 'MobileLocalValidation.swift',
                 'MobileLocal-Licenses.txt', 'commandDictionary.plist']:
        assert not (ROOT / 'macos/Sources/App/iOS' / name).exists(), name
    print('PASS: local runtime, package, resources and validation entry removed')
    if args.app:
        app = args.app
        info = plistlib.loads((app / 'Info.plist').read_bytes())
        assert info['CFBundleIdentifier'] == 'io.mamahuhu.ion.ios'
        assert info['IonCloudKitEnvironment'] == 'Development'
        for name in ['ios_system', 'files', 'shell', 'text']:
            assert not (app / 'Frameworks' / (name + '.framework')).exists(), name
        assert not (app / 'commandDictionary.plist').exists()
        assert not (app / 'MobileLocal-Licenses.txt').exists()
        executable = app / info['CFBundleExecutable']
        symbols = subprocess.check_output(['nm', str(executable)], text=True, stderr=subprocess.DEVNULL)
        for name in ['MobileLocalRuntime', 'MobileLocalTerminal', 'MobileLocalValidationView',
                     'MobileSSHValidationView', 'MobileCloudValidationView']:
            assert name not in symbols, name
        assert 'MobileSessionHistory' in symbols
        links = subprocess.check_output(['otool', '-L', str(executable)], text=True)
        assert 'ios_system.framework' not in links and 'IonCommandBridge' not in symbols
        print('PASS: ordinary Ion identity, CloudKit environment and remote session symbols; no local command frameworks/resources/entry points')


if __name__ == '__main__':
    main()
