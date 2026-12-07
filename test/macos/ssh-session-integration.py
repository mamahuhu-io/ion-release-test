#!/usr/bin/env python3
"""Local OpenSSH/SFTP acceptance checks using Ion's production Swift transport.

No user SSH config, known_hosts, keys, or remote servers are modified.
"""
import argparse
import errno
import json
import os
import pwd
import pty
import fcntl
import termios
import sys
from pathlib import Path
import select
import shlex
import socket
import subprocess
import tempfile
import time
import uuid

PROJECT = Path(__file__).resolve().parents[2]
SOURCES = PROJECT / 'macos/Sources/Features/SSH'
DAV_FRAMEWORKS = PROJECT / "macos/build/WebDAV/macos"


def run(args, *, timeout=20, **kwargs):
    result = subprocess.run(args, capture_output=True, text=True, timeout=timeout, **kwargs)
    if result.returncode != 0:
        print(result.stdout)
        print(result.stderr)
    result.check_returncode()
    return result


def wait_for_pty_exit(child, master, transcript, timeout=8):
    # Keep consuming terminal output while the session leader tears down its
    # controlling PTY. Darwin can hold the process in exit until it is drained.
    deadline = time.monotonic() + timeout
    while child.poll() is None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise subprocess.TimeoutExpired(child.args, timeout)
        if not select.select([master], [], [], min(remaining, 0.1))[0]:
            continue
        try:
            data = os.read(master, 65536)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            data = b""
        if not data:
            return child.wait(timeout=max(0, deadline - time.monotonic()))
        transcript.extend(data)
    return child.returncode


def wait_for(predicate, description):
    for _ in range(100):
        if predicate():
            return
        time.sleep(0.05)
    raise AssertionError(description)


def verify_command_line_exclusions():
    helper = str(PROJECT / 'src/shell-integration/ssh/prepare.sh')
    with tempfile.TemporaryDirectory(prefix='ion-session-', dir='/tmp') as directory:
        master, slave = pty.openpty()
        other_master, other_slave = pty.openpty()
        try:
            env = dict(os.environ, ION_SSH_BRIDGE=directory)
            env.pop('SSH_CONNECTION', None)
            env.pop('SSH_TTY', None)
            run(['/bin/sh', helper, '--bind'], env=env, stdin=slave)
            for args in [['A1', 'uptime'], ['-N', '-L', '8080:localhost:80', 'A1'],
                         ['-V'], ['user@host'], ['A1;touch bad']]:
                result = subprocess.run(['/bin/sh', helper, *args], env=env, stdin=slave, capture_output=True, timeout=5)
                assert result.returncode != 0, args
            for test_env, test_stdin in [(dict(env, SSH_CONNECTION='remote'), slave), (env, other_slave)]:
                result = subprocess.run(['/bin/sh', helper, 'A1'], env=test_env, stdin=test_stdin, capture_output=True, timeout=5)
                assert result.returncode != 0, 'Nested or inherited terminal metadata was accepted'
            assert [path.name for path in Path(directory).iterdir()] == ['terminal-tty']
        finally:
            for descriptor in [master, slave, other_master, other_slave]:
                os.close(descriptor)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--backend', choices=['openssh', 'asyncssh'], default='openssh')
    backend = parser.parse_args().backend
    verify_command_line_exclusions()
    with tempfile.TemporaryDirectory(prefix='ion-ssh-test-', dir='/tmp') as tmp:
        root = Path(tmp)
        probe = root / 'probe'
        run(['xcrun', 'swiftc', str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/L10n.swift'), str(Path(__file__).resolve().parents[2] / 'macos/Sources/Helpers/SSHCloudEnvironment.swift'), '-swift-version', '5', '-F', str(DAV_FRAMEWORKS), '-framework', 'IonDAV',
             '-Xlinker', '-rpath', '-Xlinker', str(DAV_FRAMEWORKS), '-module-cache-path', str(root / 'modules'),
             '-parse-as-library', *[str(SOURCES / f) for f in
             ['WindowAppearanceCoordinator.swift', 'ExtensionFileTrust.swift', 'ExtensionJSON.swift', 'ExtensionProcess.swift', 'SSHSyncExtensionTrust.swift', 'SSHSyncExtensionProtocol.swift', 'SSHSyncExtensionProcess.swift', 'SSHSyncExtensionRegistry.swift', 'SSHSyncExtensionCredentials.swift', 'SSHSyncExtensionBackend.swift', 'SSHWebDAVBackend.swift', 'WebDAV/SharedDAVClient.swift', 'WebDAV/SharedDAVHTTPS.swift', 'SSHVaultSync.swift', 'SSHVaultCloudKit.swift', 'SSHVaultSyncController.swift', 'SSHVaultLocalAuthentication.swift', 'SSHAskpass.swift', 'SSHVaultConnection.swift', 'SSHVault.swift', 'SSHHostCatalog.swift', 'SSHSharedModels.swift', 'SSHHostStore.swift', 'SSHSession.swift', 'SSHMultiplexTransport.swift', 'SSHSessionManager.swift', 'SSHCommandLineBridge.swift', 'SFTPActivityRegistry.swift']],
             str(PROJECT / 'test/macos/ssh-session-probe.swift'), '-o', str(probe)], timeout=180)
        for name in ['host', 'client']:
            run(['/usr/bin/ssh-keygen', '-q', '-t', 'ed25519', '-N', '', '-f', str(root / name)])
        (root / 'authorized_keys').write_text((root / 'client.pub').read_text())
        (root / 'test-password').write_text(uuid.uuid4().hex)
        (root / 'test-password').chmod(0o600)
        askpass = root / 'askpass'
        askpass.write_text('#!/bin/sh\ncat ' + shlex.quote(str(root / 'test-password')) + '\n')
        askpass.chmod(0o700)
        with socket.socket() as listener:
            listener.bind(('127.0.0.1', 0))
            port = listener.getsockname()[1]
        (root / 'sshd_config').write_text(f'''Port {port}
ListenAddress 127.0.0.1
HostKey {root}/host
PidFile {root}/pid
AuthorizedKeysFile {root}/authorized_keys
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
LogLevel VERBOSE
Subsystem sftp /usr/libexec/sftp-server
''')
        config = root / 'config'
        config.write_text(f'''Host ion-fixture
    HostName 127.0.0.1
    Port {port}
    User {pwd.getpwuid(os.getuid()).pw_name}
    IdentityFile {root}/client
    IdentitiesOnly yes
    StrictHostKeyChecking yes
    UserKnownHostsFile {root}/known_hosts
''')
        key = (root / 'host.pub').read_text().split()
        (root / 'known_hosts').write_text(f'[127.0.0.1]:{port} {key[0]} {key[1]}\n')
        directories = []
        terminals = []
        agents = []
        with (root / 'server.log').open('w') as log:
            server_args = ['/usr/sbin/sshd', '-D', '-e', '-f', str(root / 'sshd_config')]
            if backend == 'asyncssh':
                server_args = [sys.executable, str(PROJECT / 'test/macos/ssh-session-server.py'), str(root), str(port)]
            server = subprocess.Popen(server_args, stdout=log, stderr=log)
            def auth_count():
                if backend == 'asyncssh':
                    return json.loads((root / 'state.json').read_text())['authenticated']
                return (root / 'server.log').read_text().count('Accepted publickey')
            try:
                if backend == 'asyncssh':
                    wait_for(lambda: (root / 'ready').exists(), 'AsyncSSH fixture failed to start')
                else:
                    time.sleep(0.2)
                assert server.poll() is None, (root / 'server.log').read_text()
                for _ in range(2):
                    directory = run([str(probe), 'make', 'ion-fixture']).stdout.strip()
                    directories.append(directory)
                    assert Path(directory).stat().st_mode & 0o777 == 0o700
                    # Keep a terminal channel open with stdin. No persist/fork needed for fixture cleanup.
                    command = shlex.split(run([str(probe), 'command', 'ion-fixture', directory]).stdout)
                    terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(config), *command[1:], 'cat'], stdin=subprocess.PIPE,
                                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    terminals.append(terminal)
                    wait_for(lambda: subprocess.run([str(probe), 'check', 'ion-fixture', directory],
                                                    capture_output=True).returncode == 0,
                             'Master connection did not become available')
                assert directories[0] != directories[1]
                before = auth_count()
                assert before == 2, (root / 'server.log').read_text()
                for directory in directories:
                    assert 'SFTP protocol version 3' in run([str(probe), 'sftp', 'ion-fixture', directory]).stdout
                    run([str(probe), 'check', 'ion-fixture', directory])
                terminals[0].stdin.write(b'terminal remains usable\n')
                terminals[0].stdin.flush()
                assert terminals[0].stdout.readline() == b'terminal remains usable\n'
                assert auth_count() == before
                # Existing identity can authenticate automatically; block fallback even in that case.
                result = subprocess.run([str(probe), 'race', 'ion-fixture', directories[0], str(config)],
                                        capture_output=True, timeout=8)
                # The socket is still live here; first verify the same guarded arguments work.
                assert result.returncode == 0
                run([str(probe), 'stop', 'ion-fixture', directories[0]])
                result = subprocess.run([str(probe), 'race', 'ion-fixture', directories[0], str(config)],
                                        capture_output=True, timeout=8)
                assert result.returncode != 0
                assert auth_count() == before
                wait_for(lambda: terminals[0].poll() is not None, 'Owned master not stopped')
                assert not Path(directories[0]).exists()
                run([str(probe), 'check', 'ion-fixture', directories[1]])
                scenarios = []
                # Exercise actual Bash/Zsh SSH wrapper bodies with both cold and warm caches.
                fake_bin = root / 'bin'
                fake_bin.mkdir()
                fake_ion = fake_bin / 'ion'
                fake_ion.write_text('#!/bin/sh\ncase "$2" in --host=*) test "$ION_TEST_CACHE_HIT" = 1;; *) exit 0;; esac\n')
                fake_ion.chmod(0o700)
                bash_source = (PROJECT / 'src/shell-integration/bash/ion.bash').read_text()
                bash_source = bash_source[bash_source.index('# SSH Integration'):bash_source.index('# This is set to 1')]
                zsh_source = (PROJECT / 'src/shell-integration/zsh/ion-integration').read_text()
                zsh_source = zsh_source[zsh_source.index('    if [[ "$ION_SHELL_FEATURES" == *ssh-*'):
                                        zsh_source.index('    # Some zsh users manually')]
                wrappers = [('bash', '/bin/bash', bash_source), ('zsh', '/bin/zsh', zsh_source)]
                nu = '/opt/homebrew/bin/nu'
                if Path(nu).exists():
                    nu_source = (PROJECT / 'src/shell-integration/nushell/vendor/autoload/ion.nu').read_text()
                    wrappers.append(('nushell', nu, nu_source + '\nuse ion *'))
                for shell_name, shell, source in wrappers:
                    for cache_hit in ['0', '1']:
                        directory = run([str(probe), 'make', 'ion-fixture']).stdout.strip()
                        directories.append(directory)
                        command = run([str(probe), 'command', 'ion-fixture', directory]).stdout.strip()
                        command = command.replace('ssh ', 'ssh -F ' + shlex.quote(str(config)) + ' ', 1) + ' cat'
                        env = dict(os.environ, ION_SHELL_FEATURES='ssh-env,ssh-terminfo',
                                   ION_BIN_DIR=str(fake_bin), ION_TEST_CACHE_HIT=cache_hit,
                                   TERMINFO=str(PROJECT / 'zig-out/share/terminfo'))
                        shell_args = [shell, '-c', source + '\n' + command]
                        if shell_name == 'nushell':
                            shell_args.insert(1, '--no-config-file')
                        terminal = subprocess.Popen(shell_args, env=env,
                                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                        terminals.append(terminal)
                        wait_for(lambda: subprocess.run([str(probe), 'check', 'ion-fixture', directory],
                                                        capture_output=True).returncode == 0,
                                 shell_name + ' wrapper did not expose the managed socket')
                        run([str(probe), 'sftp', 'ion-fixture', directory])
                        # A cold cache setup and the terminal must share exactly one login.
                        before += 1
                        assert auth_count() == before
                        run([str(probe), 'stop', 'ion-fixture', directory])
                        scenarios.append(shell_name + (' cached' if cache_hit == '1' else ' terminfo setup'))
                if backend == 'asyncssh':
                    for method in ['password', 'keyboard-interactive']:
                        directory = run([str(probe), 'make', 'ion-fixture']).stdout.strip()
                        directories.append(directory)
                        command = shlex.split(run([str(probe), 'command', 'ion-fixture', directory]).stdout)
                        env = dict(os.environ, SSH_ASKPASS=str(askpass), SSH_ASKPASS_REQUIRE='force', DISPLAY='ion-test')
                        terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(config),
                                                     '-o', 'PubkeyAuthentication=no', '-o', 'PreferredAuthentications=' + method,
                                                     *command[1:], 'cat'], env=env, stdin=subprocess.PIPE,
                                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                        terminals.append(terminal)
                        wait_for(lambda: subprocess.run([str(probe), 'check', 'ion-fixture', directory],
                                                        capture_output=True).returncode == 0, method + ' login failed')
                        run([str(probe), 'sftp', 'ion-fixture', directory])
                        before += 1
                        assert auth_count() == before
                        run([str(probe), 'stop', 'ion-fixture', directory])
                        scenarios.append(method)
                    # Real ProxyJump forwarding, with separately authenticated jump and destination connections.
                    proxy_config = root / 'proxy-config'
                    proxy_config.write_text(config.read_text().replace('Host ion-fixture', 'Host ion-bastion ion-proxy') +
                                            '\nHost ion-proxy\n    ProxyJump ion-bastion\n')
                    directory = run([str(probe), 'make', 'ion-proxy']).stdout.strip()
                    directories.append(directory)
                    command = shlex.split(run([str(probe), 'command', 'ion-proxy', directory]).stdout)
                    terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(proxy_config), *command[1:], 'cat'],
                                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    terminals.append(terminal)
                    wait_for(lambda: subprocess.run([str(probe), 'check', 'ion-proxy', directory],
                                                    capture_output=True).returncode == 0, 'ProxyJump login failed')
                    run([str(probe), 'sftp', 'ion-proxy', directory])
                    before += 2
                    assert auth_count() == before
                    run([str(probe), 'stop', 'ion-proxy', directory])
                    scenarios.append('ProxyJump')
                    # A separate ephemeral agent never accesses the user's SSH agent or keys.
                    agent_socket = root / 'agent'
                    agent = subprocess.Popen(['/usr/bin/ssh-agent', '-D', '-a', str(agent_socket)],
                                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    agents.append(agent)
                    wait_for(agent_socket.exists, 'Test SSH Agent did not start')
                    env = dict(os.environ, SSH_AUTH_SOCK=str(agent_socket))
                    run(['/usr/bin/ssh-add', str(root / 'client')], env=env)
                    agent_config = root / 'agent-config'
                    agent_config.write_text('\n'.join(line for line in config.read_text().splitlines()
                                                     if 'IdentityFile' not in line and 'IdentitiesOnly' not in line) + '\n')
                    directory = run([str(probe), 'make', 'ion-fixture']).stdout.strip()
                    directories.append(directory)
                    command = shlex.split(run([str(probe), 'command', 'ion-fixture', directory]).stdout)
                    terminal = subprocess.Popen(['/usr/bin/ssh', '-F', str(agent_config), *command[1:], 'cat'], env=env,
                                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    terminals.append(terminal)
                    wait_for(lambda: subprocess.run([str(probe), 'check', 'ion-fixture', directory],
                                                    capture_output=True).returncode == 0, 'SSH Agent login failed')
                    run([str(probe), 'sftp', 'ion-fixture', directory])
                    before += 1
                    assert auth_count() == before
                    run([str(probe), 'stop', 'ion-fixture', directory])
                    scenarios.append('SSH Agent')
                # Execute the real command-line wrapper on a PTY through the production bridge.
                command_line_shells = []
                if backend == 'asyncssh':
                    for shell_name, shell, source in wrappers:
                        info = root / ('bridge-' + shell_name + '.json')
                        bridge_env = dict(os.environ, ION_SFTP_DIRECTORY_FOLLOW='0')
                        bridge_process = subprocess.Popen([str(probe), 'command-line', 'ion-fixture', str(config), str(info)],
                                                          env=bridge_env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                        master, slave = pty.openpty()
                        child = None
                        transcript = bytearray()
                        try:
                            wait_for(info.exists, 'Bridge did not start')
                            env = dict(os.environ, **json.loads(info.read_text()),
                                       ION_SHELL_FEATURES='ssh-env,ssh-terminfo', ION_RESOURCES_DIR=str(PROJECT / 'src'),
                                       ION_BIN_DIR=str(fake_bin), ION_TEST_CACHE_HIT='0')
                            env.pop('SSH_CONNECTION', None)
                            env.pop('SSH_TTY', None)
                            shell_args = [shell, '-c', source + '\nssh ion-fixture']
                            if shell_name == 'nushell':
                                shell_args.insert(1, '--no-config-file')
                            def own_terminal():
                                os.setsid()
                                fcntl.ioctl(0, termios.TIOCSCTTY, 0)
                            child = subprocess.Popen(shell_args, env=env, stdin=slave, stdout=slave, stderr=slave,
                                                     preexec_fn=own_terminal)
                            os.close(slave)
                            slave = -1
                            status_file = Path(str(info) + '.status')
                            wait_for(lambda: status_file.exists() and json.loads(status_file.read_text())['state'] == 'Connection available',
                                     shell_name + ' did not associate plain ssh')
                            directory = json.loads(status_file.read_text())['directory']
                            assert child.poll() is None
                            before += 1
                            assert auth_count() == before, 'Plain SSH authenticated more than once'
                            run([str(probe), 'sftp', 'ion-fixture', directory])
                            assert auth_count() == before, 'SFTP must reuse plain SSH authentication'
                            os.write(master, b'ion-fixture-exit\n')
                            wait_for(lambda: json.loads(status_file.read_text())['state'] == 'Terminal exited', shell_name + ' exit state not updated')
                            if shell_name == 'nushell':
                                # Nu's -c driver keeps PTY teardown open; the managed SSH must already have ended.
                                os.close(master)
                                master = -1
                            else:
                                assert wait_for_pty_exit(child, master, transcript) == 0, shell_name + ' did not preserve SSH exit status'
                            wait_for(lambda: not Path(directory).exists(), 'Master directory survived plain SSH exit')
                            assert auth_count() == before
                            command_line_shells.append(shell_name)
                        except Exception:
                            if master >= 0:
                                os.set_blocking(master, False)
                                try:
                                    transcript.extend(os.read(master, 65536))
                                except OSError:
                                    pass
                            if transcript:
                                print(shell_name, 'PTY:', bytes(transcript))
                            if status_file.exists():
                                print('Bridge state:', status_file.read_text())
                            raise
                        finally:
                            Path(str(info) + '.finish').touch()
                            if child is not None and child.poll() is None:
                                child.kill()
                            if slave >= 0:
                                os.close(slave)
                            if master >= 0:
                                os.close(master)
                            try:
                                stdout, stderr = bridge_process.communicate(timeout=8)
                            except subprocess.TimeoutExpired:
                                bridge_process.kill()
                                stdout, stderr = bridge_process.communicate()
                            assert bridge_process.returncode == 0, (stdout, stderr)
                assert 'manager lifecycle verified' in run([str(probe), 'manager', 'ion-fixture', str(config)]).stdout
                before += 1
                assert auth_count() == before
                print(json.dumps({'command_line_exclusions_verified': True, 'command_line_shells': command_line_shells, 'manager_lifecycle_verified': True, 'server_backend': backend, 'masters_authenticated': before, 'additional_authentications': 0,
                                  'wrapper_and_auth_scenarios': scenarios, 'sftp_handshakes': 3 + len(scenarios) + len(command_line_shells), 'terminal_survives_channel_close': True,
                                  'sessions_isolated': True, 'fallback_blocked': True,
                                  'owned_cleanup_verified': True}, indent=2))
            except Exception:
                print((root / 'server.log').read_text())
                for terminal in terminals:
                    if terminal.poll() is not None:
                        print(terminal.stderr.read().decode())
                raise
            finally:
                for directory in directories:
                    subprocess.run([str(probe), 'stop', 'ion-fixture', directory], capture_output=True)
                for terminal in terminals:
                    if terminal.poll() is None:
                        terminal.kill()
                    terminal.communicate(timeout=3)
                for agent in agents:
                    agent.terminate()
                    agent.wait(timeout=3)
                server.terminate()
                server.wait(timeout=3)


if __name__ == '__main__':
    main()
