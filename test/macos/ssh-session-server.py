#!/usr/bin/env python3
"""Optional AsyncSSH fixture when the macOS sshd child sandbox is unavailable."""
import asyncio
import json
import struct
from pathlib import Path
import sys
import asyncssh

root = Path(sys.argv[1])
port = int(sys.argv[2])
state = {'connections': 0, 'authenticated': 0, 'sftp_channels': 0}
payload = {'read': 0, 'write': 0}


def save():
    (root / 'state.json').write_text(json.dumps(state))


class Server(asyncssh.SSHServer):
    def connection_made(self, conn):
        state['connections'] += 1
        save()

    def connection_requested(self, dest_host, dest_port, orig_host, orig_port):
        # The jump fixture can only forward back to this local test server.
        return dest_host == '127.0.0.1' and dest_port == port

    def begin_auth(self, username):
        return True

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        return key == asyncssh.read_public_key(root / 'client.pub')

    def password_auth_supported(self):
        return True

    def validate_password(self, username, password):
        return password == (root / 'test-password').read_text().strip()

    def kbdint_auth_supported(self):
        return True

    def get_kbdint_challenge(self, username, lang, submethods):
        return ('Fixture MFA', 'Local test only', '', [('Password:', False), ('OTP:', False)])

    def validate_kbdint_response(self, username, responses):
        secret = (root / 'test-password').read_text().strip()
        return list(responses) == [secret, secret]

    def auth_completed(self):
        state['authenticated'] += 1
        save()


async def terminal(process):
    if process.command and 'infocmp xterm-ghostty' in process.command:
        # The fixture acknowledges terminfo setup; this checks connection sharing,
        # not the remote tic installation implementation.
        process.exit(0)
        return
    async for data in process.stdin:
        if data.strip() == "ion-fixture-exit":
            process.exit(0)
            return
        process.stdout.write(data)
    process.exit(0)


class FileServer(asyncssh.SFTPServer):
    async def scandir(self, path):
        async for entry in super().scandir(path):
            yield entry
        if path == b'/names':
            # APFS rejects invalid UTF-8; simulate a name a Linux SFTP server can return.
            yield asyncssh.SFTPName(filename=bytes([255, 254, 39, 32]),
                                   attrs=asyncssh.SFTPAttrs(size=4, permissions=0o100600))

    def open(self, path, pflags, attrs):
        if path == b'/disconnect':
            path = b'/large.bin'
        elif path == b'/names/' + bytes([255, 254, 39, 32]):
            path = b'/seed'
        return super().open(path, pflags, attrs)

    def close(self, file_obj):
        result = super().close(file_obj)
        if (root / 'mode').read_text().strip() == 'performance':
            (root / 'performance-payload.json').write_text(json.dumps(payload))
        marker = root / 'resume-close-failure'
        if marker.exists():
            marker.unlink()
            raise asyncssh.SFTPFailure('Fixture close failure before rename')
        return result

    async def rename(self, oldpath, newpath):
        if newpath == b'/race':
            (root / 'home' / 'race').write_bytes(b'concurrent keep')
        result = super().rename(oldpath, newpath)
        if newpath in [b'/uncertain', b'/queue-uncertain']:
            await asyncio.sleep(10)  # Commit succeeded, acknowledgement is withheld.
        return result

    async def stat(self, path):
        return await self.controlled_stat(path, follow=True)

    async def lstat(self, path):
        return await self.controlled_stat(path, follow=False)

    async def controlled_stat(self, path, follow):
        if path == b'/denied':
            raise asyncssh.SFTPPermissionDenied('Fixture permission denied')
        if path == b'/slow':
            await asyncio.sleep(10)
        if path == b'/bad-id':
            body = bytes([101]) + struct.pack('>IIII', 0x7fffffff, 0, 0, 0)
            self.channel.write(struct.pack('>I', len(body)) + body)
        if path == b'/disconnect':
            return super().stat(b'/large.bin')
        return super().stat(path) if follow else super().lstat(path)

    async def read(self, file_obj, offset, size):
        mode = (root / 'mode').read_text().strip()
        if mode == 'performance':
            delay = int((root / 'performance-delay-ms').read_text()) if (root / 'performance-delay-ms').exists() else 0
            if delay:
                await asyncio.sleep(delay / 1000)
        if mode == 'download-cancel':
            await asyncio.sleep(.01)
        if mode == 'disconnect' and offset >= 32768:
            self.channel.get_connection().close()
            await asyncio.sleep(10)
        data = super().read(file_obj, offset, size)
        if mode == 'performance':
            payload['read'] += len(data)
        return data

    async def write(self, file_obj, offset, data):
        if (root / 'mode').read_text().strip() == 'performance':
            payload['write'] += len(data)
            delay = int((root / 'performance-delay-ms').read_text()) if (root / 'performance-delay-ms').exists() else 0
            if delay:
                await asyncio.sleep(delay / 1000)
        if (root / 'mode').read_text().strip() == 'sync' and (root / 'sync-race-armed').exists():
            (root / 'sync-race-armed').unlink()
            (root / 'home' / 'sync-root' / 'during-transfer').write_bytes(b'concurrent target edit')
        if (root / 'mode').read_text().strip() == 'source-change' and not (root / 'source-changed').exists():
            with (root / 'local' / 'source-change.bin').open('ab') as source:
                source.write(b'changed-during-upload')
            (root / 'source-changed').touch()
        if (root / 'mode').read_text().strip() in ['upload-cancel', 'queue', 'resume']:
            await asyncio.sleep(.003 if (root / 'mode').read_text().strip() == 'resume' else .01)
        if (root / 'mode').read_text().strip() == 'pause-ui':
            await asyncio.sleep(.1)
        return super().write(file_obj, offset, data)


def sftp(channel):
    state['sftp_channels'] += 1
    save()
    if len(sys.argv) > 3 and sys.argv[3] == 'files':
        mode = (root / 'mode').read_text().strip()
        if mode == 'oversize':
            channel.write(bytes([255, 255, 255, 255]))
        elif mode == 'version4':
            channel.write(struct.pack('>IBI', 5, 2, 4))
        return FileServer(channel, chroot=str(root / 'home').encode())
    return asyncssh.SFTPServer(channel, chroot=str(root).encode())


async def main():
    save()
    server = await asyncssh.create_server(Server, '127.0.0.1', port,
                                         server_host_keys=[str(root / 'host')],
                                         process_factory=terminal, sftp_factory=sftp, line_editor=False)
    (root / 'ready').touch()
    await server.wait_closed()


asyncio.run(main())
