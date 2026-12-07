#!/usr/bin/env python3
"""Exercise the production hook in real local PTYs; no user rc/history loaded."""
import base64
import os
from pathlib import Path
import re
import sys
import tempfile
import time
import pexpect

script = Path('windows/Ion.Platform/Resources/remote-directory.sh').read_text().replace('@ION_NONCE@', 'A' * 32)
command = 'eval "$(printf \'%s\' \'' + base64.b64encode(script.encode()).decode() + '\' | base64 -d)"'
pattern = re.compile('\x1b]1337;SetUserVar=IonCwd_' + 'A' * 32 + '=([A-Za-z0-9+/=]+)\x07')
checks = 0

def check(value, label):
    global checks
    assert value, label
    checks += 1
    print('PASS shell', label, flush=True)

with tempfile.TemporaryDirectory(prefix='ion-p4-shell-') as temporary:
    root = Path(temporary).resolve()
    nested = root / "中文😀 space ' literal"
    nested.mkdir()
    for executable in sys.argv[1:] or ['/opt/homebrew/bin/bash', '/bin/zsh']:
        bash = Path(executable).name == 'bash'
        env = dict(os.environ, ZDOTDIR=str(root), HOME=str(root), HISTFILE='/dev/null', PS1='ION> ', PROMPT='ION> ', LC_ALL='en_US.UTF-8')
        child = pexpect.spawn(executable, ['--noprofile', '--norc', '-i'] if bash else ['-f', '-i'], env=env, cwd=str(root), encoding='utf-8', timeout=10, dimensions=(32, 180))
        trace=open('/tmp/ion-p4-shell-'+Path(executable).name+'.trace','w')
        child.logfile=trace
        try:
            child.expect_exact('ION> ')
            if bash:
                child.sendline("PROMPT_COMMAND='__ion_test_status=$?; __ion_test_count=$((${__ion_test_count:-0}+1))'")
            else:
                child.sendline("__ion_user_hook() { __ion_test_count=$((${__ion_test_count:-0}+1)); }; precmd_functions=(__ion_user_hook)")
            child.expect_exact('ION> ')
            def install():
                # Drain readline/ZLE echo while sending the production command.
                for offset in range(0, len(command), 256):
                    child.send(command[offset:offset+256])
                    try:
                        while True: child.read_nonblocking(65536, timeout=.01)
                    except pexpect.TIMEOUT: pass
                child.sendline("")
            install()
            def report(expected):
                deadline=time.monotonic()+10
                while True:
                    child.expect(pattern,timeout=max(.1,deadline-time.monotonic()))
                    value = base64.b64decode(child.match.group(1)).decode()
                    if value == expected:
                        return
            report('cwd:' + str(root))
            check(True, executable + ' install and current directory')
            child.expect_exact('ION> ')
            child.sendline('cd -- ' + "'" + str(nested).replace("'", "'\\''") + "'")
            report('busy'); report('cwd:' + str(nested))
            check(True, executable + ' preexec and Unicode/quoted cwd')
            child.expect_exact('ION> ')
            child.sendline('printf "USER_HOOK_%s\\n" "$__ion_test_count"')
            child.expect(re.compile(r'USER_HOOK_([0-9]+)'))
            check(int(child.match.group(1)) >= 3, executable + ' existing prompt hook preserved')
            report('cwd:' + str(nested));child.expect_exact('ION> ')
            if bash:
                child.sendline('false');report('cwd:' + str(nested));child.expect_exact('ION> ')
                child.sendline('printf "USER_STATUS_%s\\n" "$__ion_test_status"');child.expect_exact('USER_STATUS_1')
                check(True, 'Bash existing prompt hook receives command exit status')
                report('cwd:' + str(nested));child.expect_exact('ION> ')
            child.sendline('TMUX=fixture');report('suspended');child.expect_exact('ION> ')
            child.sendline('unset TMUX');report('cwd:' + str(nested));child.expect_exact('ION> ')
            check(True, executable + ' tmux/screen guard and recovery')
            install();report('cwd:' + str(nested));child.expect_exact('ION> ')
            child.sendline('ion_cwd_off');report('disabled');child.expect_exact('ION> ')
            child.sendline('printf "OFF_%s\\n" "$__ion_test_count"');child.expect(re.compile(r'OFF_([0-9]+)'));count=int(child.match.group(1));child.expect_exact('ION> ')
            check(count >= 7, executable + ' reinstallation/off preserve user hook')
            if bash:
                cases = [
                    ('unset', 'unset PROMPT_COMMAND'),
                    ('empty', "unset PROMPT_COMMAND; PROMPT_COMMAND=''"),
                    ('comment', "unset PROMPT_COMMAND; PROMPT_COMMAND=': # user trailing comment'"),
                    ('sparse-array', "unset PROMPT_COMMAND; PROMPT_COMMAND=([0]=':' [3]=':')"),
                ]
                for label, setup in cases:
                    child.sendline(setup + '; __ion_expected=$(declare -p PROMPT_COMMAND 2>/dev/null)')
                    child.expect_exact('ION> ')
                    install();report('cwd:' + str(nested));child.expect_exact('ION> ')
                    child.sendline('cd -- ' + "'" + str(root).replace("'", "'\\''") + "'")
                    report('busy');report('cwd:' + str(root));child.expect_exact('ION> ')
                    child.sendline('ion_cwd_off');report('disabled');child.expect_exact('ION> ')
                    child.sendline('[ "$(declare -p PROMPT_COMMAND 2>/dev/null)" = "$__ion_expected" ]; printf "RESTORE_%s\\n" "$?"')
                    child.expect_exact('RESTORE_0');child.expect_exact('ION> ')
                    check(True, executable + ' ' + label + ' hook follows and restores exact declaration')
                    child.sendline('cd -- ' + "'" + str(nested).replace("'", "'\\''") + "'")
                    child.expect_exact('ION> ')
            child.sendline('exit');child.expect(pexpect.EOF)
        finally:
            child.close(force=True);trace.close()
print('PASS shell', checks, 'checks')
