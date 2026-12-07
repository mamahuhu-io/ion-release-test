#!/usr/bin/env python3
"""Exercise shipped shell wrappers on local PTYs without opening an SSH connection."""
import fcntl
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

ROOT = Path(__file__).resolve().parents[2]
bash = (ROOT / 'src/shell-integration/bash/ion.bash').read_text()
bash = bash[bash.index('# SSH Integration'):bash.index('# This is set to 1')]
zsh = (ROOT / 'src/shell-integration/zsh/ion-integration').read_text()
zsh = zsh[zsh.index('    if [[ "$ION_SHELL_FEATURES" == *ssh-*'):zsh.index('    # Some zsh users manually')]
wrappers = [('bash', '/bin/bash', bash), ('zsh', '/bin/zsh', zsh)]
if shutil.which('nu'):
    wrappers.append(('nushell', shutil.which('nu'),
                     (ROOT / 'src/shell-integration/nushell/vendor/autoload/ion.nu').read_text() + '\nuse ion *'))


def terminal_owner():
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


for name, shell, source in wrappers:
    for scenario in ['slow-unlock', 'cancelled', 'interrupt', 'timeout', 'unsupported', 'external', 'external-fallback', 'vault-fallback', 'invalid-vault']:
        with tempfile.TemporaryDirectory(prefix='ion-session-', dir='/tmp') as bridge_root, \
             tempfile.TemporaryDirectory(prefix='ion-session-', dir='/tmp') as session_root, \
             tempfile.TemporaryDirectory(prefix='ion-cli-wait-', dir='/tmp') as temporary:
            bridge, session, root = Path(bridge_root), Path(session_root), Path(temporary)
            fallback = root / 'fallback-ran'
            fake = root / 'ssh'
            fake.write_text('#!/bin/sh\ntouch ' + shlex.quote(str(fallback)) + '\nexit 0\n')
            fake.chmod(0o700)
            script = session / 'terminal.sh'
            script.write_text("#!/bin/sh\nprintf '%s\\n' PREPARED_CONNECTION\n")
            script.chmod(0o600)
            master, slave = pty.openpty()
            env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ['PATH'],
                       ION_SSH_BRIDGE=str(bridge), ION_SHELL_FEATURES='', ION_RESOURCES_DIR=str(ROOT / 'src'))
            env.pop('SSH_CONNECTION', None); env.pop('SSH_TTY', None)
            command = '-V' if scenario == 'unsupported' else ('A3' if scenario.startswith('external') else ('--ion-vault' if scenario == 'invalid-vault' else '--ion-vault A3'))
            args = [shell, '-c', source + '\nssh ' + command]
            if name == 'nushell': args.insert(1, '--no-config-file')
            child = subprocess.Popen(args, env=env, stdin=slave, stdout=slave, stderr=slave, preexec_fn=terminal_owner)
            os.close(slave)
            data = bytearray(); request = None; released = False; interrupted = False; started = time.monotonic()
            try:
                while child.poll() is None:
                    elapsed = time.monotonic() - started
                    assert elapsed < 12, (name, scenario, bytes(data))
                    if request is None:
                        request = next(bridge.glob('request-*'), None)
                        if request:
                            assert (request / 'alias').read_text() == ('A3' if scenario.startswith('external') else 'vault:A3')
                            if scenario not in ['timeout', 'external', 'external-fallback', 'vault-fallback']:
                                (request / 'state').write_text('authenticating')
                    if request and not released and scenario == 'external':
                        (request / 'response').write_text(str(script)); released = True
                    if request and not released and scenario in ['external-fallback', 'vault-fallback']:
                        (request / 'fallback').touch(); released = True
                    if request and not released and scenario == 'slow-unlock' and elapsed >= 4:
                        assert child.poll() is None, 'Old three-second deadline was not extended'
                        (request / 'state').write_text('preparing')
                        (request / 'response').write_text(str(script)); released = True
                    if request and not released and scenario == 'cancelled':
                        (request / 'failure').write_text('cancelled'); released = True
                    if request and scenario == 'interrupt' and elapsed > .3 and not interrupted:
                        os.killpg(child.pid, signal.SIGINT); interrupted = True
                    ready, _, _ = select.select([master], [], [], .02)
                    if ready:
                        try: data.extend(os.read(master, 65536))
                        except OSError: pass
                while select.select([master], [], [], 0)[0]:
                    try:
                        chunk = os.read(master, 65536)
                        if not chunk: break
                        data.extend(chunk)
                    except OSError: break
                output = data.decode(errors='replace')
                if scenario in ['unsupported', 'external-fallback']:
                    assert fallback.exists(), (name, scenario, output)
                else:
                    assert not fallback.exists(), ('Unexpected standard SSH fallback', name, scenario, output)
                    if scenario in ['slow-unlock', 'external']:
                        assert child.returncode == 0 and 'PREPARED_CONNECTION' in output, (name, output)
                        assert output.count('waiting for SSH vault unlock') == (1 if scenario == 'slow-unlock' else 0), (name, output)
                        assert (request / 'accepted').exists(), (name, output)
                    else:
                        assert child.returncode != 0, (name, scenario, output)
                        assert 'PREPARED_CONNECTION' not in output, (name, scenario, output)
                        for _ in range(50):
                            if request is None or not request.exists(): break
                            time.sleep(.02)
                        assert request is None or not request.exists(), ('Request survived cancellation', name, scenario)
                print(name, scenario, 'OK')
            finally:
                if child.poll() is None: os.killpg(child.pid, signal.SIGKILL)
                child.wait(timeout=5); os.close(master)
print('SHELL_VAULT_WAIT_CANCEL_AND_NO_FALLBACK_PASSED')
