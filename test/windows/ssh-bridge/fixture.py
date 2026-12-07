#!/usr/bin/env python3
"""Trusted loopback-only probe fixture. The shell is NOT an OS sandbox.

Only use with this repository's fixed probe commands, never untrusted clients.
SFTP is chrooted; the real /bin/sh PTY runs as the invoking macOS user.
"""
import asyncio
import errno
import fcntl
import json
import os
import pathlib
import pty
import signal
import struct
import subprocess
import sys
import termios
import asyncssh

root = pathlib.Path(sys.argv[1]).resolve()
port = int(sys.argv[2])
delay = float(sys.argv[3]) if len(sys.argv) > 3 else 0
shell_kind = sys.argv[4] if len(sys.argv) > 4 else 'sh'
if shell_kind not in ['sh', 'bash', 'zsh']: raise ValueError('Unsupported fixture shell')
if not 0 <= delay <= 0.1:
    raise ValueError('Fixture delay must be between 0 and 0.1 seconds')
root.mkdir(parents=True, exist_ok=True)
(root / 'hello.txt').write_text('PUBLIC bridge fixture 中文😀\n')
(root / '中文😀').mkdir(exist_ok=True)
(root / '中文😀' / 'hello.txt').write_text('PUBLIC nested fixture\n')
log_path = root.parent / 'connections.jsonl'
next_id = 0
children = {}
handlers = {}
live_connections = {}
# Ephemeral fixture-only key, never reads the user SSH directory.
client_key = asyncssh.generate_private_key('ssh-ed25519')
(root.parent / 'client-key').write_bytes(client_key.export_private_key('openssh'))
(root.parent / 'client-key').chmod(0o600)
(root.parent / 'client-key-rejected').write_bytes(asyncssh.generate_private_key('ssh-ed25519').export_private_key('openssh'))
(root.parent / 'client-key-rejected').chmod(0o600)

def log(event, **fields):
    with log_path.open('a') as out:
        out.write(json.dumps(dict(event=event, **fields), ensure_ascii=False) + '\n')


def stop_child(child, sig):
    if child.poll() is not None:
        return
    try:
        os.killpg(child.pid, sig)
    except (ProcessLookupError, PermissionError):
        # macOS can reject killpg for an already dying group. Popen checks the
        # owned child again before signalling its PID; no unrelated group needed.
        try: child.send_signal(sig)
        except (ProcessLookupError, PermissionError): pass

class Server(asyncssh.SSHServer):
    def connection_made(self, conn):
        global next_id
        next_id += 1
        self.id = next_id
        conn.probe_id = self.id
        live_connections[self.id] = conn
        log('connection', id=self.id)
    def begin_auth(self, username): return True
    def public_key_auth_supported(self): return True
    def validate_public_key(self, username, key):
        self.key_used = username == 'fixture' and key == client_key.convert_to_public()
        return self.key_used
    def auth_completed(self):
        if getattr(self, 'key_used', False):
            log('authentication', id=self.id, success=True, method='publickey')
    def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
        # Only allow the fixture to jump back into itself.
        allowed = dest_host == '127.0.0.1' and dest_port == port
        log('forward', id=self.id, allowed=allowed)
        return allowed
    def password_auth_supported(self): return True
    def validate_password(self, username, password):
        self.key_used = False
        ok = username == 'fixture' and password == 'PUBLIC-BRIDGE-FIXTURE'
        log('authentication', id=self.id, success=ok)
        return ok
    def connection_lost(self, exc):
        log('disconnected', id=self.id)
        live_connections.pop(self.id, None)
        # A transport abort need not produce stream EOF promptly. Ensure the
        # fixture's own PTY processes exit, waking the output/child waiters.
        for child in children.pop(self.id, []):
            stop_child(child, signal.SIGKILL)
        for task in handlers.pop(self.id, []):
            task.cancel()

class Files(asyncssh.SFTPServer):
    def __init__(self, channel):
        log('sftp', id=channel.get_connection().probe_id)
        super().__init__(channel, chroot=str(root))
    def map_path(self, path):
        if shell_kind != 'sh':
            prefix = os.fsencode(root)
            if path == prefix or path.startswith(prefix + b'/'):
                path = path[len(prefix):] or b'/'
        return super().map_path(path)
    def reverse_map_path(self, path):
        virtual = super().reverse_map_path(path) # always enforce temporary-root containment
        return os.fsencode(root) + (virtual if virtual != b'/' else b'') if shell_kind != 'sh' else virtual
    async def read(self, file_obj, offset, size):
        if delay: await asyncio.sleep(delay)
        return super().read(file_obj, offset, size)
    async def write(self, file_obj, offset, data):
        if delay: await asyncio.sleep(delay)
        return super().write(file_obj, offset, data)

async def shell(process):
    identity = process.channel.get_connection().probe_id
    remote_shell = {'sh':'/bin/sh', 'bash':'/opt/homebrew/bin/bash', 'zsh':'/bin/zsh'}[shell_kind]
    automatic = process.command is not None and process.command.startswith("sh -c '# Ion directory bootstrap v1:") and shell_kind != 'sh'
    if process.command is not None and not automatic:
        probe = process.command.startswith("sh -c 'command -v mktemp") and shell_kind != 'sh'
        log('exec', id=identity, allowed=probe or process.command == 'ion-p3-native-check', capability=probe)
        if probe:
            child = await asyncio.create_subprocess_exec('/bin/sh', '-c', process.command,
                stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
                env={**os.environ, 'SHELL':remote_shell})
            stdout, stderr = await asyncio.wait_for(child.communicate(), 10)
            process.stdout.write(stdout); process.stderr.write(stderr); process.exit(child.returncode)
        else:
            process.stdout.write(b'P3_NATIVE_OK\n' if process.command == 'ion-p3-native-check' else b'UNSUPPORTED_FIXTURE_COMMAND\n')
            process.exit(23 if process.command == 'ion-p3-native-check' else 127)
        return
    handler = asyncio.current_task()
    handlers.setdefault(identity, set()).add(handler)
    log('shell', id=identity, automatic=automatic)
    master, slave = pty.openpty()
    def size(cols, rows, *_):
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))
        log('resize', id=identity, cols=cols, rows=rows)
    size(*process.term_size)
    def setup():
        os.setsid()
        fcntl.ioctl(0, termios.TIOCSCTTY, 0)
    try:
        shell_command = {'sh':['/bin/sh','-i'], 'bash':['/opt/homebrew/bin/bash','--noprofile','--norc','-i'], 'zsh':['/bin/zsh','-f','-i']}[shell_kind]
        if automatic: shell_command = ['/bin/sh','-c',process.command]
        home = root.parent / 'shell-home'; home.mkdir(exist_ok=True)
        temporary = root.parent / 'remote-tmp'; temporary.mkdir(exist_ok=True)
        child = subprocess.Popen(shell_command, stdin=slave, stdout=slave, stderr=slave,
                                 cwd=root, preexec_fn=setup,
                                 env={**os.environ, 'ION_FIXTURE_ID':str(identity), 'ION_FIXTURE_CONTROL':str(root / '.ion-p4-control'), 'ION_FIXTURE_TMUX':f'ion-p4-{os.getpid()}-{identity}', 'ION_FIXTURE_KEY':str(root.parent / 'client-key'), 'ION_FIXTURE_KNOWN':str(root.parent / 'known-hosts'), 'SHELL':remote_shell, 'TMPDIR':str(temporary), 'HOME':str(home), 'ZDOTDIR':str(home), 'HISTFILE':'/dev/null', 'PS1':'PROBE$ ', 'PROMPT':'PROBE$ ', 'LC_ALL':'en_US.UTF-8', 'TERM':'xterm-256color'})
    except Exception as exc:
        log('spawn-error', id=identity, error=type(exc).__name__)
        os.close(slave); os.close(master)
        raise
    children.setdefault(identity, []).append(child)
    os.close(slave)
    os.set_blocking(master, False)
    loop = asyncio.get_running_loop()
    eof = loop.create_future()
    def output():
        try:
            data = os.read(master, 16384)
            if data:
                process.stdout.write(data)
                return
        except BlockingIOError:
            return
        except BrokenPipeError:
            # Expected when the backpressure test cancels an active channel.
            stop_child(child, signal.SIGHUP)
        except OSError as exc:
            if exc.errno != errno.EIO: raise
        loop.remove_reader(master)
        if not eof.done(): eof.set_result(None)
    loop.add_reader(master, output)
    async def input_loop():
        while True:
            try: data = await process.stdin.read(16384)
            except asyncssh.TerminalSizeChanged as exc:
                size(*exc.term_size)
                continue
            if not data: return
            if b'\x03' in data: log('ctrl-c-byte', id=identity)
            offset = 0
            while offset < len(data):
                try:
                    written = os.write(master, data[offset:])
                    if not written: raise BrokenPipeError('PTY write returned zero')
                    offset += written
                except BlockingIOError:
                    writable = loop.create_future()
                    def wake():
                        if not writable.done(): writable.set_result(None)
                    loop.add_writer(master, wake)
                    try: await writable
                    finally: loop.remove_writer(master)
    task = asyncio.create_task(input_loop())
    reported = False
    try:
        done, _ = await asyncio.wait([eof, task], return_when=asyncio.FIRST_COMPLETED)
        if task in done and not eof.done():
            stop_child(child, signal.SIGHUP)
        code = await asyncio.to_thread(child.wait)
        if not eof.done(): await asyncio.wait_for(eof, 3)
        log('shell-exit', id=identity, code=code)
        reported = True
        process.exit(max(0, code))
    finally:
        # A fast nested OpenSSH exit can deliver connection_lost during cleanup.
        # Stop advertising this handler before its final await to avoid double cancellation.
        if identity in handlers: handlers[identity].discard(handler)
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)
        loop.remove_reader(master)
        os.close(master)
        stop_child(child, signal.SIGKILL)
        await asyncio.to_thread(child.wait)
        if not reported:
            log('shell-exit', id=identity, code=child.returncode)
        log('child-reaped', id=identity, pid=child.pid, code=child.returncode)
        if shell_kind != 'sh' and pathlib.Path('/opt/homebrew/bin/tmux').exists():
            # Only this connection's unique test namespace; never a user server.
            subprocess.run(['/opt/homebrew/bin/tmux', '-L', f'ion-p4-{os.getpid()}-{identity}', 'kill-server'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
        if identity in children and child in children[identity]:
            children[identity].remove(child)
        if identity in handlers:
            handlers[identity].discard(handler)

async def faults():
    control = root / '.ion-p4-control'
    while True:
        await asyncio.sleep(.05)
        if not control.exists(): continue
        request = control.read_text().strip(); control.unlink()
        operation, identity = request.split(':', 1)
        identity = int(identity); connection = live_connections.get(identity)
        if connection is None: continue
        if operation == 'drop':
            log('fault-drop', id=identity); connection.abort()
        elif operation == 'stall':
            # Test-only pinned AsyncSSH transport. No host firewall/network changes.
            connection._transport.pause_reading()
            log('fault-stall', id=identity)
            asyncio.get_running_loop().call_later(12, connection.abort)
        else: raise ValueError('Unsupported fault injection')

async def main():
    key = asyncssh.generate_private_key('ssh-ed25519')
    (root.parent / 'fingerprint.txt').write_text(key.get_fingerprint())
    (root.parent / 'host-public').write_bytes(key.export_public_key())
    (root.parent / 'known-hosts').write_bytes(f'[127.0.0.1]:{port} '.encode() + key.export_public_key())
    async with asyncssh.listen('127.0.0.1', port, server_factory=Server,
                               server_host_keys=[key], process_factory=shell,
                               sftp_factory=Files, encoding=None, line_editor=False):
        print(f'BRIDGE_FIXTURE_READY {port}', flush=True)
        watcher = asyncio.create_task(faults())
        try: await asyncio.Future()
        finally:
            watcher.cancel(); await asyncio.gather(watcher, return_exceptions=True)

try:
    asyncio.run(main())
except KeyboardInterrupt:
    pass
