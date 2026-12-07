#!/usr/bin/env python3
"""Loopback, disposable SFTP fixture with scoped transfer fault injection. Never serves user directories."""
import asyncio, pathlib, sys, logging
import asyncssh

root = pathlib.Path(sys.argv[1]).resolve()
root.mkdir(parents=True, exist_ok=True)
allow_management = "--file-management" in sys.argv[2:]
logging.basicConfig(filename=str(root.parent/'protocol-debug.log'),level=logging.DEBUG)
asyncssh.set_debug_level(1)
(root / '中文😀').mkdir(exist_ok=True)
(root / '中文😀' / 'hello.txt').write_text('SFTP public fixture 中文\n')
(root / 'readme.txt').write_text('PUBLIC SFTP FIXTURE')
(root / 'preview').mkdir(exist_ok=True)
for name, data in {
    'utf8.txt': 'PUBLIC 中文😀\n<not-markup>\ttext'.encode(),
    'utf8-bom.txt': b'\xef\xbb\xbf' + 'PUBLIC 中文'.encode(),
    'utf16le.txt': b'\xff\xfe' + 'PUBLIC 中文😀'.encode('utf-16le'),
    'utf16be.txt': b'\xfe\xff' + 'PUBLIC 中文😀'.encode('utf-16be'),
    'binary.bin': b'PUBLIC\x00BINARY', 'invalid.txt': b'\xff\x80',
    'odd-utf16.txt': b'\xff\xfeA', 'bidi.txt': 'PUBLIC\u202eTXT'.encode(),
    'empty.txt': b'', 'limit.txt': b'x' * (256 * 1024),
    'over.txt': b'x' * (256 * 1024 + 1)
}.items(): (root / 'preview' / name).write_bytes(data)
if not (root / 'preview-link').is_symlink(): (root / 'preview-link').symlink_to('preview/utf8.txt')
(root / 'slow').mkdir(exist_ok=True)
(root / 'huge').mkdir(exist_ok=True)
(root / 'denied').mkdir(exist_ok=True)
(root / 'uploads').mkdir(exist_ok=True)
for directory, names in [('case-collision',['A.txt','a.TXT']),('reserved',['CON.txt']),('normalized-collision',['é.txt','e\u0301.txt'])]:
    (root / directory).mkdir(exist_ok=True)
    for name in names: (root / directory / name).write_text('PUBLIC COLLISION FIXTURE')
if not (root / 'directory-link').is_symlink():
    (root / 'directory-link').symlink_to('中文😀', target_is_directory=True)
key_path = root / 'fixture-host.pem'
key = asyncssh.read_private_key(key_path) if key_path.exists() else asyncssh.generate_private_key('ssh-ed25519')
if not key_path.exists():
    key_path.write_bytes(key.export_private_key('pkcs8-pem'))

class Server(asyncssh.SSHServer):
    def begin_auth(self, username): self.user=username; return True
    def password_auth_supported(self): return True
    def validate_password(self, username, password):
        return username in ('fixture', 'no-sftp', 'corrupt', 'slow-transfer', 'no-space', 'symlink-partial', 'no-replace') and password == 'PUBLIC-SFTP-FIXTURE'
    def connection_requested(self, host, port, *_):
        return host == '127.0.0.1' and port == 22324

async def shell(process):
    process.stdout.write('SFTP_TERMINAL_READY\r\n')
    while True:
        try:
            line = await process.stdin.readline()
        except asyncssh.TerminalSizeChanged:
            continue
        if not line:
            return
        if line.strip() == 'ion-title-start':
            process.stdout.write('\x1b]7;file://ion-fixture/srv/backend\x07\x1b]133;C;cmdline_url=vim\x07')
            continue
        if line.strip() == 'ion-title-end':
            process.stdout.write('\x1b]133;D;0\x07\x1b]133;A\x07\x1b]7;file://ion-fixture/srv/idle\x07')
            continue
        if line.strip() == 'drop':
            process.channel.get_connection().abort()
            return
        process.stdout.write('REPLY:' + line.strip() + '\r\n')

class Files(asyncssh.SFTPServer):
    def __init__(self, channel):
        super().__init__(channel, chroot=str(root))
        self.fixture_user = channel.get_connection().get_extra_info('username')
    async def scandir(self, path):
        collisions = {b'/case-collision':['A.txt','a.TXT'], b'/normalized-collision':['é.txt','e\u0301.txt']}
        if path in collisions:
            for name in collisions[path]:
                attrs = super().lstat(path+b'/'+name.encode())
                yield asyncssh.SFTPName(name.encode(), attrs=attrs)
            return
        if path == b'/denied': raise asyncssh.SFTPPermissionDenied('Fixture permission denied')
        if path == b'/slow':
            await asyncio.sleep(1)
        if path == b'/huge':
            for i in range(10001):
                yield asyncssh.SFTPName(f'entry-{i}'.encode(), attrs=asyncssh.SFTPAttrs(permissions=0o100644))
        else:
            async for name in super().scandir(path): yield name
    def open(self, path, flags, attrs):
        if path == b'/fixture-host.pem' or b'/denied/' in path:
            raise asyncssh.SFTPPermissionDenied('Fixture permission denied')
        if flags & (asyncssh.FXF_WRITE | asyncssh.FXF_CREAT) and not (path.startswith(b'/uploads/') and path.rsplit(b'/',1)[-1].startswith(b'.ion-transfer-')):
            raise asyncssh.SFTPPermissionDenied('Only dedicated upload temporary files are writable')
        return super().open(path, flags, attrs)
    async def read(self, file_obj, offset, size):
        if self.fixture_user == 'slow-transfer': await asyncio.sleep(0.03)
        return super().read(file_obj, offset, size)
    def write(self, file_obj, offset, data):
        if self.fixture_user == 'no-space':
            raise asyncssh.SFTPNoSpaceOnFilesystem('Injected disposable fixture storage exhaustion')
        if self.fixture_user == 'corrupt' and data:
            data = bytes([data[0] ^ 1]) + data[1:]
        return super().write(file_obj, offset, data)
    def mkdir(self, path, attrs):
        if not path.startswith(b'/uploads/'):
            raise asyncssh.SFTPPermissionDenied('Only dedicated fixture upload directories may be created')
        return super().mkdir(path, attrs)
    def close(self, file_obj):
        import os
        path = pathlib.Path(os.fsdecode(file_obj.name))
        result = super().close(file_obj)
        if self.fixture_user == 'symlink-partial' and path.is_relative_to(root / 'uploads') and path.name.startswith('.ion-transfer-') and path.exists() and not path.is_symlink():
            path.unlink()
            path.symlink_to(root / 'readme.txt')
        return result
    def remove(self, path):
        if not allow_management or not path.startswith(b'/uploads/') or b'..' in path.split(b'/'):
            raise asyncssh.SFTPPermissionDenied('Removal is limited to the explicit disposable management fixture')
        return super().remove(path)
    def rmdir(self, path):
        if not allow_management or not path.startswith(b'/uploads/') or b'..' in path.split(b'/'):
            raise asyncssh.SFTPPermissionDenied('Directory removal is limited to disposable uploads')
        return super().rmdir(path)
    def posix_rename(self, old, new):
        if self.fixture_user == 'no-replace': raise asyncssh.SFTPOpUnsupported('Atomic replacement intentionally unsupported')
        if not old.startswith(b'/uploads/') or not new.startswith(b'/uploads/'):
            raise asyncssh.SFTPPermissionDenied('Replacement is limited to disposable uploads')
        return super().posix_rename(old, new)
    def rename(self, old, new):
        if allow_management and not old.rsplit(b'/',1)[-1].startswith(b'.ion-transfer-') and old.startswith(b'/uploads/') and new.startswith(b'/uploads/') and b'..' not in old.split(b'/') and b'..' not in new.split(b'/'):
            return super().rename(old, new)
        if not (old.startswith(b'/uploads/') and old.rsplit(b'/',1)[-1].startswith(b'.ion-transfer-')) or old.rsplit(b'/',1)[0]!=new.rsplit(b'/',1)[0]:
            raise asyncssh.SFTPPermissionDenied('Rename outside fixture upload area')
        if new.rsplit(b'/', 1)[-1].startswith(b'race-'):
            pathlib.Path(self.map_path(new).decode()).write_text('CONCURRENT-WINNER')
            raise asyncssh.SFTPFailure('Concurrent target exists')
        if new.rsplit(b'/', 1)[-1].startswith(b'no-rename-'):
            raise asyncssh.SFTPOpUnsupported('No safe rename')
        # Use no-clobber hard link + unlink in fixture so a concurrent target wins.
        import os
        os.link(self.map_path(old), self.map_path(new))
        os.unlink(self.map_path(old))
        if new.rsplit(b'/', 1)[-1].startswith(b'lost-ack-'):
            self.channel.get_connection().abort()
        return None

async def main():
    async with asyncssh.create_server(Server, '127.0.0.1', 22324,
                                     server_host_keys=[key], process_factory=shell,
                                     sftp_factory=Files, encoding='utf-8'):
        async with asyncssh.create_server(Server, '127.0.0.1', 22325,
                                         server_host_keys=[key], process_factory=shell, encoding='utf-8'):
            print('READY SFTP loopback 22324 / no-SFTP 22325', key.get_fingerprint(), flush=True)
            await asyncio.Event().wait()

asyncio.run(main())
