#!/usr/bin/env python3
"""Exercise production bootstrap under fresh PTYs, including OpenSSH overlay parsing."""
import fcntl
import hashlib
import json
import socket
import sys
import os
from pathlib import Path
import pty
import select
import shlex
import shutil
import signal
import subprocess
import tempfile
import termios
import time

PROJECT = Path(__file__).resolve().parents[2]
SOURCES = PROJECT / 'macos/Sources/Features/SSH'


def run(args):
    return subprocess.run(args, capture_output=True, text=True, check=True, timeout=45).stdout.strip()


def main():
    with tempfile.TemporaryDirectory(prefix='ion-cwd-regression-', dir='/tmp') as tmp:
        root = Path(tmp).resolve()
        probe = root / 'probe'
        run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-module-cache-path', str(root / 'modules'),
             '-parse-as-library', *[str(SOURCES / f) for f in
             ['SSHVaultSync.swift', 'SSHVaultCloudKit.swift', 'SSHVaultSyncController.swift', 'SSHVaultLocalAuthentication.swift', 'SSHAskpass.swift', 'SSHVaultConnection.swift', 'SSHVault.swift', 'SSHHostCatalog.swift', 'SSHSharedModels.swift', 'SSHHostStore.swift', 'SSHSession.swift', 'SSHMultiplexTransport.swift', 'SSHSessionManager.swift', 'SFTPActivityRegistry.swift']],
             str(PROJECT / 'test/macos/ssh-session-probe.swift'), '-o', str(probe)])
        for key in ['host', 'client']:
            run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(root / key)])
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
        public = (root / 'host.pub').read_text().split()
        (root / 'known_hosts').write_text(f'[127.0.0.1]:{port} {public[0]} {public[1]}\n')
        with (root / 'server.log').open('w') as log:
            server = subprocess.Popen([sys.executable, str(PROJECT / 'test/macos/ssh-directory-bootstrap-server.py'),
                                       str(root), str(port)], stdout=log, stderr=log)
        try:
            for _ in range(100):
                if (root / 'ready').exists(): break
                if server.poll() is not None: raise AssertionError((root / 'server.log').read_text())
                time.sleep(.05)
            assert (root / 'ready').exists()
            exercise(root, probe, port)
        finally:
            server.terminate()
            server.wait(timeout=5)


def exercise(root, probe, port):
        shells = ['/bin/bash', '/bin/zsh']
        results = []
        for shell in shells:
            for attempt in range(2):
                print(f'Checking {shell} fresh connection {attempt + 1}', flush=True)
                alias = f'ion-cwd-{Path(shell).name}-{attempt}'
                directory = Path(run([str(probe), 'make', alias]))
                try:
                    command = shlex.split(run([str(probe), 'interactive-command', alias, str(directory)]))
                    overlay = Path(command[command.index('-F') + 1])
                    # Resolve only this fixture, never read the user's SSH config during testing.
                    text = overlay.read_text()
                    text = '\n'.join(line for line in text.splitlines() if not line.startswith('Include ')) + '\n'
                    overlay.write_text(text)
                    included = root / 'fixture ssh config'
                    included.write_text(f'Host *\n    HostName 127.0.0.1\n    Port {port}\n    User fixture\n    IdentityFile {root}/client\n    IdentitiesOnly yes\n    StrictHostKeyChecking yes\n    UserKnownHostsFile {root}/known_hosts\n')
                    overlay.write_text(text + f'Include "{included}"\n')
                    config = run(['/usr/bin/ssh', '-G', '-F', str(overlay), alias])
                    remote = next(line[len('remotecommand '):] for line in config.splitlines() if line.startswith('remotecommand '))
                    assert 'requesttty force' in config
                    # -G leaves literal percent escaping intact; transport expands %% before exec.
                    assert '%s' in remote
                    home = root / f'home-{Path(shell).name}-{attempt}'
                    home.mkdir()
                    folder = home / 'space 中文%20'
                    folder.mkdir()
                    scratch = root / f'scratch-{Path(shell).name}-{attempt}'
                    scratch.mkdir()
                    if shell.endswith('bash'):
                        startup = home / '.bash_profile'
                        if attempt == 0:
                            startup.write_text("export ION_STARTUP_SEEN=1\nPROMPT_COMMAND=\"printf 'PRESERVED_CALLBACK\\n'\"\n")
                        else:
                            startup.write_text("export ION_STARTUP_SEEN=1\nPROMPT_COMMAND=(\"printf 'PRESERVED_CALLBACK\\n'\")\n")
                    else:
                        startup = home / '.zshrc'
                        startup.write_text("export ION_STARTUP_SEEN=1\nprecmd() { printf 'PRESERVED_CALLBACK\\n'; }\n")
                    original = hashlib.sha256(startup.read_bytes()).hexdigest()
                    master, slave = pty.openpty()
                    env = dict(os.environ, HOME=str(home), SHELL=shell, TMPDIR=str(scratch), TERM='xterm-256color')
                    env.pop('ZDOTDIR', None)
                    env.pop('BASH_ENV', None)
                    def child_setup():
                        os.setsid()
                        fcntl.ioctl(0, termios.TIOCSCTTY, 0)
                    (root / 'bootstrap.json').write_text(json.dumps({'shell': shell, 'home': str(home), 'scratch': str(scratch)}))
                    child = subprocess.Popen(command, cwd=home, env=env,
                                             stdin=slave, stdout=slave, stderr=slave, preexec_fn=child_setup)
                    os.close(slave)
                    output = bytearray()
                    def wait_report(path):
                        expected = b'\x1b]7;kitty-shell-cwd://' + alias.encode() + str(path).encode() + b'\x07'
                        deadline = time.monotonic() + 8
                        while expected not in output:
                            if time.monotonic() >= deadline:
                                raise AssertionError(f'{shell} missing report: {output.decode(errors="replace")}')
                            if select.select([master], [], [], .1)[0]:
                                output.extend(os.read(master, 65536))
                    try:
                        wait_report(home)
                        before = json.loads((root / 'state.json').read_text())['authenticated']
                        run([str(probe), 'sftp', alias, str(directory)])
                        assert json.loads((root / 'state.json').read_text())['authenticated'] == before
                        output.clear()
                        os.write(master, ('cd ' + shlex.quote(str(folder)) + '\n').encode())
                        wait_report(folder)
                        assert b'PRESERVED_CALLBACK' in output, output
                        output.clear()
                        os.write(master, b'printf "STARTUP=%s\\n" "$ION_STARTUP_SEEN"\n')
                        wait_report(folder)
                        assert b'STARTUP=1' in output, output
                        os.write(master, b'exit\n')
                        deadline = time.monotonic() + 8
                        while list(scratch.glob('ion-cwd.*')) and time.monotonic() < deadline:
                            time.sleep(.05)
                        assert not list(scratch.glob('ion-cwd.*')), 'Remote temporary startup files were not removed'
                        # ControlPersist deliberately keeps the master alive after the terminal exits.
                        run([str(probe), 'stop', alias, str(directory)])
                        # Test teardown stops the retained foreground client in finally.
                        assert hashlib.sha256(startup.read_bytes()).hexdigest() == original
                        results.append({'shell': shell, 'fresh_connection': attempt + 1, 'directory_hook': True,
                                        'startup_and_callback_preserved': True, 'temporary_files_removed': True})
                    finally:
                        if child.poll() is None:
                            os.killpg(child.pid, signal.SIGKILL)
                            child.wait()
                        os.close(master)
                finally:
                    shutil.rmtree(directory, ignore_errors=True)
        print({'fresh_connections': results, 'ssh': json.loads((root / 'state.json').read_text())})


if __name__ == '__main__':
    main()
