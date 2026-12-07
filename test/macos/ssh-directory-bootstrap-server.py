#!/usr/bin/env python3
"""Local authenticated SSH fixture which executes only the generated bootstrap."""
import asyncio
import json
import os
from pathlib import Path
import sys
import asyncssh

root = Path(sys.argv[1])
state = {'authenticated': 0, 'sftp_channels': 0}


class Server(asyncssh.SSHServer):
    def begin_auth(self, username): return True
    def public_key_auth_supported(self): return True
    def validate_public_key(self, username, key): return key == asyncssh.read_public_key(root / 'client.pub')
    def auth_completed(self):
        state['authenticated'] += 1
        (root / 'state.json').write_text(json.dumps(state))


async def terminal(process):
    config = json.loads((root / 'bootstrap.json').read_text())
    env = dict(os.environ, HOME=config['home'], SHELL=config['shell'], TMPDIR=config['scratch'], TERM='xterm-256color')
    env.pop('ZDOTDIR', None)
    env.pop('BASH_ENV', None)
    child = await asyncio.create_subprocess_exec('/bin/sh', '-c', process.command, cwd=config['home'], env=env,
                                                 stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
                                                 stderr=asyncio.subprocess.PIPE)
    async def feed():
        while data := await process.stdin.read(65536):
            child.stdin.write(data)
            await child.stdin.drain()
        child.stdin.close()
    async def copy(source, destination):
        while data := await source.read(65536): destination.write(data)
    tasks = [asyncio.create_task(feed()), asyncio.create_task(copy(child.stdout, process.stdout)),
             asyncio.create_task(copy(child.stderr, process.stderr))]
    try:
        code = await child.wait()
        await asyncio.gather(*tasks[1:])
        process.exit(code)
    finally:
        tasks[0].cancel()
        await asyncio.gather(tasks[0], return_exceptions=True)
        if child.returncode is None:
            child.kill()
            await child.wait()


def sftp(channel):
    state['sftp_channels'] += 1
    (root / 'state.json').write_text(json.dumps(state))
    return asyncssh.SFTPServer(channel, chroot=str(root))


async def main():
    (root / 'state.json').write_text(json.dumps(state))
    server = await asyncssh.create_server(Server, '127.0.0.1', int(sys.argv[2]),
                                         server_host_keys=[str(root / 'host')], process_factory=terminal,
                                         sftp_factory=sftp, encoding=None)
    (root / 'ready').touch()
    await server.wait_closed()


asyncio.run(main())
