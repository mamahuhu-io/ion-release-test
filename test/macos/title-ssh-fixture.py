#!/usr/bin/env python3
"""Two loopback SSH endpoints for title UI acceptance; requires asyncssh.

Usage: python title-ssh-fixture.py /tmp/ion-title-fixture
Use its generated ssh_config with `command ssh -F <path> alpha` / beta.
Commands codex/stop/nested/report/back and cd / or cd /srv/backend emit controlled OSC metadata;
exit ends the connection and drop simulates a transport failure.
The server does not run user commands or open external network connections.
"""
import asyncio, asyncssh, json, sys
from pathlib import Path
root=Path(sys.argv[1]).resolve()
root.mkdir(parents=True, exist_ok=True)
async def terminal(process):
    name=process.get_extra_info('username')
    report=lambda host, path='/srv/backend': process.stdout.write(f'\x1b]7;kitty-shell-cwd://{host}{path}\x07')
    if name != 'unknown': report(name)
    process.stdout.write('SSH fixture ready\r\n')
    while True:
        try:
            line = await process.stdin.readline()
        except (asyncssh.TerminalSizeChanged, asyncssh.SignalReceived):
            continue
        if not line: process.exit(0); return
        line=line.strip()
        if line=='exit': process.exit(0); return
        if line=='codex':
            process.stdout.write('\x1b]133;C;cmdline=codex\x07\x1b]2;Changing status text\x07')
        elif line=='stop':
            process.stdout.write('\x1b]133;D;0\x07'); report(name)
        elif line=='nested':
            process.stdout.write('\x1b]133;C;cmdline=ssh inner\x07')
        elif line=='report': report('inner')
        elif line=='cd /': report(name, '/')
        elif line=='cd /srv/backend': report(name)
        elif line=='back':
            process.stdout.write('\x1b]133;D;0\x07'); report(name)
        elif line=='drop': process.channel.abort(); return
        process.stdout.write('fixture> ')
class Server(asyncssh.SSHServer):
    def begin_auth(self,user): return False
async def main():
    key=asyncssh.generate_private_key('ssh-ed25519')
    servers=[]
    for _ in range(2):
        server=await asyncssh.create_server(Server,'127.0.0.1',0,server_host_keys=[key],process_factory=terminal)
        servers.append(server)
    ports=[s.get_port() for s in servers]
    (root/'ports.json').write_text(json.dumps(ports))
    config=''
    for alias,port in zip(['alpha','beta'],ports):
        config+=f'Host {alias}\n HostName 127.0.0.1\n Port {port}\n User {alias}\n StrictHostKeyChecking no\n UserKnownHostsFile /dev/null\n LogLevel ERROR\n'
    (root/'ssh_config').write_text(config)
    await asyncio.Event().wait()
asyncio.run(main())
