#!/usr/bin/env python3
"""Disposable loopback SSH/PTTY fixture. Requires AsyncSSH; no system sshd changes.

Run with a new temporary directory and a chosen high port. Generates fixture
keys and prints disposable login details. Ctrl+C stops the server. The shell
runs as the current user, so use only on a trusted local development machine.
"""
import asyncio
import fcntl
import json
import os
from pathlib import Path
import pty
import struct
import subprocess
import sys
import termios

import asyncssh

root = Path(sys.argv[1]).resolve()
port = int(sys.argv[2])
root.mkdir(mode=0o700, parents=True, exist_ok=True)
password = 'ion-local-test-only'
for name in ('host', 'client', 'client-encrypted', 'rsa', 'rsa-encrypted'):
    target = root / name
    if not target.exists():
        subprocess.run(['/usr/bin/ssh-keygen', '-q', '-t', 'rsa' if name.startswith('rsa') else 'ed25519', '-f', str(target),
                        '-N', 'ion-test-passphrase' if name.endswith('encrypted') else ''], check=True)
        target.chmod(0o600)
state = {'connections': 0, 'password_attempts': 0, 'authenticated': 0, 'sessions': 0, 'resizes': []}


def checkpoint():
    (root / 'state.json').write_text(json.dumps(state))


class Server(asyncssh.SSHServer):
    def connection_made(self, conn):
        state['connections'] += 1
        checkpoint()
    def begin_auth(self, username): return True
    def password_auth_supported(self): return True
    def public_key_auth_supported(self): return True
    def validate_password(self, username, value):
        state['password_attempts'] += 1
        checkpoint()
        return username == 'ion-test' and value == password
    def validate_public_key(self, username, key):
        return username == 'ion-test' and any(key == asyncssh.read_public_key(root / (name + '.pub'))
                                             for name in ('client', 'client-encrypted', 'rsa', 'rsa-encrypted'))
    def auth_completed(self):
        state['authenticated'] += 1
        checkpoint()


async def terminal(process):
    master, slave = pty.openpty()
    def size(cols, rows):
        fcntl.ioctl(master, termios.TIOCSWINSZ, struct.pack('HHHH', max(1, rows), max(1, cols), 0, 0))
        state['resizes'].append([cols, rows])
        checkpoint()
    cols, rows, _, _ = process.get_terminal_size()
    size(cols, rows)
    child = subprocess.Popen(['/bin/zsh', '-f', '-i'], stdin=slave, stdout=slave, stderr=slave,
        cwd=root, start_new_session=True, preexec_fn=lambda: fcntl.ioctl(slave, termios.TIOCSCTTY, 0),
        env={'HOME': str(root), 'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'TERM': 'xterm-256color',
             'LANG': 'en_US.UTF-8', 'PS1': 'Ion SSH fixture %# '})
    os.close(slave)
    state['sessions'] += 1
    checkpoint()
    loop = asyncio.get_running_loop()
    ended = asyncio.Event()
    def read():
        try:
            data = os.read(master, 65536)
            if data: process.stdout.write(data)
            else: ended.set()
        except OSError: ended.set()
    loop.add_reader(master, read)
    async def feed():
        while True:
            try:
                data = await process.stdin.read(65536)
                if not data: return
                os.write(master, data)
            except asyncssh.TerminalSizeChanged as event:
                size(event.width, event.height)
    async def auto_exit():
        await asyncio.sleep(3)
        os.write(master, b'exit\n')
    automatic = asyncio.create_task(auto_exit()) if (root / 'auto-exit').exists() else None
    feeder = asyncio.create_task(feed())
    waiter = asyncio.create_task(asyncio.to_thread(child.wait))
    stopper = asyncio.create_task(ended.wait())
    try:
        await asyncio.wait([feeder, waiter, stopper], return_when=asyncio.FIRST_COMPLETED)
        if child.poll() is None: child.terminate()
        process.exit(await asyncio.to_thread(child.wait))
    finally:
        loop.remove_reader(master)
        os.close(master)
        feeder.cancel(); stopper.cancel()
        if automatic: automatic.cancel()
        if child.poll() is None: child.kill()
        await asyncio.gather(feeder, waiter, stopper, return_exceptions=True)


async def main():
    checkpoint()
    server = await asyncssh.create_server(Server, '127.0.0.1', port, server_host_keys=[str(root / 'host')],
                                         process_factory=terminal, encoding=None)
    print(json.dumps({'host': '127.0.0.1', 'port': port, 'username': 'ion-test', 'password': password,
                      'keys': str(root), 'fingerprint': asyncssh.read_public_key(root / 'host.pub').get_fingerprint()}), flush=True)
    await server.wait_closed()


asyncio.run(main())
