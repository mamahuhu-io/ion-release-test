#!/usr/bin/env python3
"""Production Swift SFTP operations against a local authenticated SSH fixture."""
import json
import hashlib
import os
from pathlib import Path
import pwd
import plistlib
import shlex
import socket
import select
import subprocess
import sys
import tempfile
import time

PROJECT = Path(__file__).resolve().parents[2]
SSH = PROJECT / 'macos/Sources/Features/SSH'
DAV_FRAMEWORKS = PROJECT / "macos/build/WebDAV/macos"


def run(args, timeout=60):
    r = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
    if r.returncode:
        print(r.stdout, r.stderr)
    r.check_returncode()
    return r


def main():
    with tempfile.TemporaryDirectory(prefix='ion-sftp-test-', dir='/tmp') as tmp:
        root = Path(tmp)
        sources = [str(SSH / name) for name in ['SSHSyncExtensionTrust.swift', 'SSHSyncExtensionProtocol.swift', 'SSHSyncExtensionProcess.swift', 'SSHSyncExtensionRegistry.swift', 'SSHSyncExtensionCredentials.swift', 'SSHSyncExtensionBackend.swift', 'SSHWebDAVBackend.swift', 'WebDAV/SharedDAVClient.swift', 'WebDAV/SharedDAVHTTPS.swift', 'WindowAppearanceCoordinator.swift', 'SSHVaultSync.swift', 'SSHVaultCloudKit.swift', 'SSHVaultSyncController.swift', 'SSHVaultLocalAuthentication.swift', 'SSHAskpass.swift', 'SSHVaultConnection.swift', 'SSHVault.swift', 'SSHHostCatalog.swift', 'SSHSharedModels.swift', 'SSHHostStore.swift', 'SSHSession.swift',
                   'SSHMultiplexTransport.swift', 'SSHSessionManager.swift', 'SSHCommandLineBridge.swift', 'SFTPActivityRegistry.swift',
                   'SFTPProtocol.swift', 'SFTPConnection.swift', 'SFTPClient.swift', 'SFTPListFilter.swift', 'SFTPFileListInteraction.swift', 'SFTPBrowserModel.swift', 'SFTPTransferQueue.swift', 'SFTPTransferExecutor.swift', 'SFTPSynchronizationAdmission.swift', 'SFTPTransferBatch.swift', 'SFTPDirectoryRefreshPolicy.swift', 'SFTPLocalPath.swift', 'SFTPRecursiveTransfer.swift', 'SFTPRecursiveQueue.swift', 'SFTPDirectorySync.swift', 'SFTPDirectorySyncModel.swift', 'SFTPTextPreview.swift', 'SFTPPreviewKeyboardMonitor.swift', 'SFTPTextPreviewModel.swift', 'SFTPHighlighterProtocol.swift', 'ExtensionFileTrust.swift', 'ExtensionJSON.swift', 'ExtensionProcess.swift', 'SFTPHighlighterProcess.swift', 'SFTPHighlighterSettings.swift', 'SFTPHighlighterClient.swift', 'SFTPDroppedUpload.swift', 'SFTPTransferResume.swift', 'SFTPVerification.swift', 'SFTPConflictResolution.swift']]
        compile_args = ['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-F', str(DAV_FRAMEWORKS), '-framework', 'IonDAV',
             '-Xlinker', '-rpath', '-Xlinker', str(DAV_FRAMEWORKS), '-module-cache-path', str(root / 'modules'), '-parse-as-library']
        run(compile_args + sources + [str(PROJECT / 'test/macos/sftp-service-probe.swift'), '-o', str(root / 'service')], timeout=180)
        run(compile_args + sources + [str(PROJECT / 'test/macos/ssh-session-probe.swift'), '-o', str(root / 'session')], timeout=180)
        ui_app = None
        if os.environ.get('ION_SFTP_UI_SMOKE') == '1':
            ui_app = PROJECT / 'macos/build/SFTPUISmoke.app'
            executable = ui_app / 'Contents/MacOS/sftp-ui-probe'
            executable.parent.mkdir(parents=True, exist_ok=True)
            ui_sources = [str(SSH / name) for name in ['SFTPBrowserView.swift', 'SFTPInterfaceComponents.swift', 'SFTPTransferQueueView.swift', 'SFTPDirectorySyncView.swift', 'SFTPListSearchField.swift', 'SFTPTextPreviewView.swift', 'SFTPHighlighterSettingsView.swift', 'SFTPUploadDropView.swift', 'SFTPConflictPresentation.swift']]
            run(compile_args + ['-target', os.uname().machine + '-apple-macos13.0', '-Xfrontend', '-disable-sandbox'] + sources + ui_sources + [str(PROJECT / 'test/macos/sftp-ui-probe.swift'), '-o', str(executable)])
            (ui_app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
                'CFBundleExecutable': 'sftp-ui-probe', 'CFBundleIdentifier': 'io.mamahuhu.ion.sftp-smoke',
                'CFBundleName': 'Ion SFTP UI Smoke', 'CFBundlePackageType': 'APPL',
                'CFBundleVersion': '1', 'CFBundleShortVersionString': '1.0',
                'CFBundleDisplayName': 'Ion SFTP UI Smoke', 'CFBundleInfoDictionaryVersion': '6.0', 'NSPrincipalClass': 'NSApplication',
                'NSHighResolutionCapable': True, 'LSMinimumSystemVersion': '13.0'}))
        probe = str(root / 'session')
        for name in ['host', 'client']:
            run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(root / name)])
        (root / 'test-password').write_text('unused-local-fixture-password')
        home = root / 'home'
        home.mkdir()
        local = root / 'local'
        local.mkdir()
        block = bytes(range(256)) * 256
        for path in [home / 'large.bin', local / 'large.bin']:
            with path.open('wb') as f:
                for _ in range(256):
                    f.write(block)
        (local / 'small.bin').write_bytes(b'replacement')
        (local / 'empty.bin').touch()
        (local / 'source-change.bin').write_bytes(block * 16)
        if os.environ.get('ION_SFTP_UI_SMOKE') != '1':
            with (local / 'memory.bin').open('wb') as f:
                for _ in range(2048):
                    f.write(block)
        (home / 'existing').write_bytes(b'keep')
        (home / 'seed').write_bytes(b'seed')
        (home / 'preview.css').write_text('/* 中文 */ .rule { color: red; }\n' * 4000)
        (home / 'preview-empty').touch()
        (home / 'link').symlink_to('seed')
        (home / 'names').mkdir()
        (home / 'names' / '中文 空格').write_bytes(b'UTF-8 filename')
        (home / 'many').mkdir()
        for i in range(600):
            (home / 'many' / f'entry-{i}').touch()
        with (home / 'sparse').open('wb') as f:
            f.truncate(6 * 1024 * 1024 * 1024)
            f.seek(6 * 1024 * 1024 * 1024 - 8)
            f.write(b'tail-64!')
        with socket.socket() as s:
            s.bind(('127.0.0.1', 0))
            port = s.getsockname()[1]
        pub = (root / 'host.pub').read_text().split()
        (root / 'known_hosts').write_text(f'[127.0.0.1]:{port} {pub[0]} {pub[1]}\n')
        config = root / 'config'
        config.write_text(f'''Host ion-sftp-fixture
    HostName 127.0.0.1
    Port {port}
    User {pwd.getpwuid(os.getuid()).pw_name}
    IdentityFile {root}/client
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile {root}/known_hosts
''')
        directory = None
        terminal = None
        server_log = (root / 'server.log').open('w')
        server = subprocess.Popen([sys.executable, str(PROJECT / 'test/macos/ssh-session-server.py'), str(root), str(port), 'files'],
                                  stdout=server_log, stderr=server_log)
        try:
            for _ in range(100):
                if (root / 'ready').exists():
                    break
                time.sleep(.05)
            assert (root / 'ready').exists(), (root / 'server.log').read_text()
            directory = run([probe, 'make', 'ion-sftp-fixture']).stdout.strip()
            command = shlex.split(run([probe, 'command', 'ion-sftp-fixture', directory]).stdout)
            terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(config), *command[1:], 'cat'], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            for _ in range(100):
                if subprocess.run([probe, 'check', 'ion-sftp-fixture', directory], capture_output=True).returncode == 0:
                    break
                time.sleep(.05)
            run([probe, 'check', 'ion-sftp-fixture', directory])
            if ui_app:
                pause_review = os.environ.get('ION_SFTP_PAUSE_REVIEW') == '1'
                (root / 'mode').write_text('pause-ui' if pause_review else 'ui')
                resources = ui_app / 'Contents/Resources'
                resources.mkdir(exist_ok=True)
                (resources / 'fixture.json').write_text(json.dumps({'alias': 'ion-sftp-fixture', 'directory': directory,
                                                                 'finish': str(root / 'ui-finished'), 'port': port,
                                                                 'pauseUpload': str(local / 'large.bin') if pause_review else None,
                                                                 'conflictUpload': str(local / 'small.bin') if os.environ.get('ION_SFTP_CONFLICT_REVIEW') == '1' else None}))
                run(['/usr/bin/codesign', '--force', '--sign', '-', str(ui_app)])
                print(json.dumps({'ui_app': str(ui_app), 'fixture_root': str(root), 'socket_directory': directory}), flush=True)
                deadline = time.monotonic() + 900
                while not (root / 'ui-finished').exists():
                    if time.monotonic() > deadline:
                        raise TimeoutError('Close the UI smoke app to finish the fixture')
                    time.sleep(.5)
                state = json.loads((root / 'state.json').read_text())
                assert state['authenticated'] == 1, state
                print(json.dumps({'ui_fixture_finished': True, 'ui_app_quit': (root / 'ui-finished').read_text() == 'finished', 'initial_authentications': 1,
                                  'additional_authentications': 0, 'sftp_channels': state['sftp_channels']}), flush=True)
                return
            results = []
            file_seconds = None
            terminal_latencies = []
            modes = ['conflicts', 'resume', 'files', 'browser', 'queue', 'batches', 'recursive', 'sync', 'memory', 'source-change', 'timeout', 'cancel', 'bounded', 'bad-id', 'oversize', 'version4',
                         'upload-cancel', 'download-cancel', 'commit-timeout', 'drop-client', 'disconnect']
            requested_modes = os.environ.get('ION_SFTP_TEST_MODES')
            if requested_modes:
                requested = requested_modes.split(',')
                assert set(requested).issubset(modes + ['performance']), 'Unknown SFTP test mode'
                modes = requested
            for mode in modes:
                (root / 'mode').write_text(mode)
                command = [str(root / 'service'), 'ion-sftp-fixture', directory, str(local), mode]
                if mode == 'performance':
                    assert __import__('shutil').disk_usage(root).free > 8 * 1024**3, 'Performance test needs 8 GiB free space'
                started = time.monotonic()
                if mode == 'queue':
                    operation = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    try:
                        deadline = time.monotonic() + 60
                        while operation.poll() is None:
                            assert time.monotonic() < deadline, 'Queue probe timed out'
                            time.sleep(.1)
                            echo_start = time.monotonic()
                            terminal.stdin.write(b'terminal during queue\n')
                            terminal.stdin.flush()
                            assert select.select([terminal.stdout], [], [], 2)[0], 'Terminal blocked during queue'
                            assert terminal.stdout.readline() == b'terminal during queue\n'
                            terminal_latencies.append(time.monotonic() - echo_start)
                        stdout, stderr = operation.communicate(timeout=3)
                        assert operation.returncode == 0, (stdout, stderr)
                    finally:
                        if operation.poll() is None:
                            operation.kill()
                            operation.communicate(timeout=3)
                else:
                    run(command, timeout=900 if mode == 'performance' else 600 if mode == 'batches' else 180)
                if mode == 'performance':
                    stats = json.loads((local / 'performance-stats.json').read_text())
                    print(json.dumps(stats, indent=2), flush=True)
                    if os.environ.get('ION_SFTP_PERFORMANCE_OUTPUT'):
                        Path(os.environ['ION_SFTP_PERFORMANCE_OUTPUT']).write_text(json.dumps(stats, indent=2) + '\n')
                if mode == 'memory':
                    with (local / 'memory.bin').open('rb') as source:
                        expected = hashlib.file_digest(source, 'sha256').digest()
                    for name in ['memory-a', 'memory-b']:
                        with (home / name).open('rb') as transferred:
                            assert hashlib.file_digest(transferred, 'sha256').digest() == expected
                if mode == 'files':
                    file_seconds = round(time.monotonic() - started, 3)
                results.append(mode)
                print("PASS " + mode, flush=True)
                if mode == 'commit-timeout':
                    assert (home / 'uncertain').read_bytes() == (local / 'small.bin').read_bytes()
                if mode != 'disconnect':
                    run([probe, 'check', 'ion-sftp-fixture', directory])
                    terminal.stdin.write(b'terminal survives\n')
                    terminal.stdin.flush()
                    assert terminal.stdout.readline() == b'terminal survives\n'
                    assert not (home / 'cancel-upload').exists()
            state = json.loads((root / 'state.json').read_text())
            assert state['authenticated'] == 1, state
            raw_root = root / 'raw'
            raw_root.mkdir()
            for name in ['host', 'client.pub']:
                (raw_root / name).write_bytes((root / name).read_bytes())
            (raw_root / 'host').chmod(0o600)
            with socket.socket() as s:
                s.bind(('127.0.0.1', 0))
                raw_port = s.getsockname()[1]
            raw_config = root / 'raw-config'
            raw_config.write_text(config.read_text().replace('ion-sftp-fixture', 'ion-sftp-raw-fixture')
                                  .replace(f'Port {port}', f'Port {raw_port}'))
            with (root / 'known_hosts').open('a') as f:
                f.write(f'[127.0.0.1]:{raw_port} {pub[0]} {pub[1]}\n')
            raw_server = subprocess.Popen([sys.executable, str(PROJECT / 'test/macos/sftp-response-server.py'),
                                           str(raw_root), str(raw_port)], stdout=server_log, stderr=server_log)
            raw_terminal = None
            raw_directory = None
            try:
                for _ in range(100):
                    if (raw_root / 'raw-ready').exists():
                        break
                    time.sleep(.05)
                assert (raw_root / 'raw-ready').exists()
                raw_directory = run([probe, 'make', 'ion-sftp-raw-fixture']).stdout.strip()
                command = shlex.split(run([probe, 'command', 'ion-sftp-raw-fixture', raw_directory]).stdout)
                raw_terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(raw_config), *command[1:], 'cat'],
                                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                for _ in range(100):
                    if subprocess.run([probe, 'check', 'ion-sftp-raw-fixture', raw_directory], capture_output=True).returncode == 0:
                        break
                    time.sleep(.05)
                for mode in ['reordered', 'malformed-attrs', 'excess-data', 'verification-pipeline']:
                    (raw_root / 'raw-mode').write_text(mode)
                    result = run([str(root / 'service'), 'ion-sftp-raw-fixture', raw_directory, str(local), mode])
                    if mode == 'verification-pipeline':
                        print(result.stdout.strip(), flush=True)
                    results.append(mode)
                    print("PASS " + mode, flush=True)
                    run([probe, 'check', 'ion-sftp-raw-fixture', raw_directory])
                raw_state = json.loads((raw_root / 'raw-state.json').read_text())
                assert raw_state['authenticated'] == 1
                assert 1 < raw_state['peak_reads'] <= 8, raw_state
                assert raw_state['verification_bytes'] == 8 * 1024 * 1024, raw_state
            finally:
                if raw_directory:
                    subprocess.run([probe, 'stop', 'ion-sftp-raw-fixture', raw_directory], capture_output=True)
                if raw_terminal:
                    if raw_terminal.poll() is None:
                        raw_terminal.kill()
                    raw_terminal.communicate(timeout=3)
                raw_server.terminate()
                raw_server.wait(timeout=3)
            print(json.dumps({'passed_scenarios': results, 'initial_authentications': 2,
                              'additional_authentications': 0, 'sftp_channels': state['sftp_channels'] + raw_state['sftp_channels'],
                              'file_scenario_seconds': file_seconds,
                              'binary_roundtrip_bytes': 16 * 1024 * 1024 if 'files' in results else None,
                              'large_directory_entries': 600, 'sparse_file_size': 6 * 1024 * 1024 * 1024,
                              'terminal_survives_channel_failures': True,
                              'memory_stress': json.loads((local / 'memory-stats.json').read_text()) if (local / 'memory-stats.json').exists() else None,
                              'terminal_echoes_during_queue': len(terminal_latencies),
                              'maximum_terminal_echo_seconds': round(max(terminal_latencies, default=0), 3)}, indent=2))
        except Exception:
            print((root / 'server.log').read_text()[-3000:])
            raise
        finally:
            if directory:
                subprocess.run([probe, 'stop', 'ion-sftp-fixture', directory], capture_output=True)
            if terminal:
                if terminal.poll() is None:
                    terminal.kill()
                terminal.communicate(timeout=3)
            server.terminate()
            server.wait(timeout=3)
            server_log.close()


if __name__ == '__main__':
    main()
