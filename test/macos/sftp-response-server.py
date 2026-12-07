#!/usr/bin/env python3
"""Minimal authenticated SSH subsystem for deliberate SFTP response ordering/errors."""
import asyncio
import json
from pathlib import Path
import struct
import sys
import asyncssh

root = Path(sys.argv[1])
port = int(sys.argv[2])
state = {'authenticated': 0, 'sftp_channels': 0, 'peak_reads': 0, 'verification_bytes': 0}


class Session(asyncssh.SSHServerSession):
    def __init__(self):
        self.buffer = bytearray()
        self.terminal = False
        self.pending = []
        self.pending_reads = 0

    def connection_made(self, channel):
        self.channel = channel

    def exec_requested(self, command):
        self.terminal = command == 'cat'
        return self.terminal

    def subsystem_requested(self, subsystem):
        if subsystem != 'sftp':
            return False
        state['sftp_channels'] += 1
        (root / 'raw-state.json').write_text(json.dumps(state))
        return True

    def reply(self, kind, ident, body):
        content = bytes([kind]) + struct.pack('>I', ident) + body
        self.channel.write(struct.pack('>I', len(content)) + content)

    def data_received(self, data, datatype):
        if self.terminal:
            self.channel.write(data)
            return
        self.buffer.extend(data)
        while len(self.buffer) >= 4:
            size = struct.unpack('>I', self.buffer[:4])[0]
            if len(self.buffer) < size + 4:
                break
            packet = bytes(self.buffer[4:4 + size])
            del self.buffer[:4 + size]
            kind = packet[0]
            if kind == 1:
                self.channel.write(struct.pack('>IBI', 5, 2, 3))
                continue
            ident = struct.unpack('>I', packet[1:5])[0]
            if kind in (7, 17):
                length = struct.unpack('>I', packet[5:9])[0]
                path = packet[9:9 + length]
                if path == b'/malformed-attrs':
                    self.reply(105, ident, struct.pack('>I', 0x40000000))
                else:
                    self.pending.append((ident, 11 if path == b'/first' else 22))
                    if len(self.pending) == 2:
                        for request_id, size in reversed(self.pending):
                            self.reply(105, request_id, struct.pack('>IQ', 1, size))
                        self.pending.clear()
            elif kind == 3:
                self.reply(102, ident, struct.pack('>I', 1) + b'h')
            elif kind == 5:
                mode = (root / 'raw-mode').read_text() if (root / 'raw-mode').exists() else ''
                if mode == 'verification-pipeline':
                    length = struct.unpack('>I', packet[5:9])[0]
                    offset, requested = struct.unpack('>QI', packet[9 + length:21 + length])
                    size = min(requested, max(0, 4 * 1024 * 1024 - offset))
                    data = bytes([(offset // 32768) % 251]) * size
                    self.pending_reads += 1
                    state['peak_reads'] = max(state['peak_reads'], self.pending_reads)
                    state['verification_bytes'] += size
                    def respond(request_id=ident, body=struct.pack('>I', size) + data):
                        self.pending_reads -= 1
                        self.reply(103, request_id, body)
                        (root / 'raw-state.json').write_text(json.dumps(state))
                    asyncio.get_running_loop().call_later(.005 + ((7 - offset // 32768) % 8) * .0002, respond)
                else:
                    # One byte was requested, but two bytes are deliberately returned.
                    self.reply(103, ident, struct.pack('>I', 2) + b'ab')
            elif kind == 4:
                self.reply(101, ident, struct.pack('>III', 0, 0, 0))


class Server(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        return key == asyncssh.read_public_key(root / 'client.pub')

    def auth_completed(self):
        state['authenticated'] += 1
        (root / 'raw-state.json').write_text(json.dumps(state))

    def session_requested(self):
        return Session()


async def main():
    server = await asyncssh.create_server(Server, '127.0.0.1', port,
                                         server_host_keys=[str(root / 'host')], encoding=None)
    (root / 'raw-ready').touch()
    await server.wait_closed()


asyncio.run(main())
