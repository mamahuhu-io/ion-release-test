#!/usr/bin/env python3
"""Real PTY checks for the production startup wrapper; isolated HOME/TMPDIR only."""
import base64
import hashlib
import json
import os
import pathlib
import re
import shlex
import sys
import tempfile
import pexpect

repo = pathlib.Path(__file__).resolve().parents[3]
resources = repo / 'windows/Ion.Platform/Resources'
tracker = (resources / 'remote-directory.sh').read_text()
bootstrap = (resources / 'remote-directory-bootstrap.sh').read_text()
source = (repo / 'windows/Ion.Platform/SSHDirectoryIntegration.cs').read_text()
probe = json.loads('"' + re.search(r'const string Probe="(.*)";', source).group(1) + '"')
count = 0

def check(ok, label):
    global count
    if not ok: raise AssertionError(label)
    count += 1
    print('PASS startup', label, flush=True)

def run(shell):
    import subprocess
    env = {**os.environ, 'SHELL':shell}
    result = subprocess.run(['/bin/sh','-c',probe],env=env,capture_output=True,timeout=10)
    check(result.returncode == 0 and result.stdout.endswith(b'ION_CWD_SUPPORTED_V1'), shell + ' capability executes real shell')
    with tempfile.TemporaryDirectory(prefix='ion-auto-shell-') as temporary:
        root = pathlib.Path(temporary).resolve(); home = root/'home'; home.mkdir(); work = root/'work'; work.mkdir(); cache = root/'tmp'; cache.mkdir()
        sentinel = cache/'keep'; sentinel.write_text('PUBLIC unrelated file')
        log = home/'startup-events'
        zsh = pathlib.Path(shell).name == 'zsh'
        if zsh:
            custom = home/'custom'; custom.mkdir()
            (home/'.zshenv').write_text('ZDOTDIR="$HOME/custom"\n')
            (custom/'.zprofile').write_text('printf "profile\\n" >> "$HOME/startup-events"\n')
            (custom/'.zshrc').write_text('printf "rc\\n" >> "$HOME/startup-events"\nPROMPT="ION_AUTO_PROMPT> "\numask 077\nprecmd() { printf "PUBLIC_USER_HOOK\\n"; }\n')
            (custom/'.zlogin').write_text('printf "login\\n" >> "$HOME/startup-events"\n')
        else:
            (home/'.bash_profile').write_text('printf "profile\\n" >> "$HOME/startup-events"\n. "$HOME/.bashrc"\n')
            (home/'.bashrc').write_text('printf "rc\\n" >> "$HOME/startup-events"\nPS1="ION_AUTO_PROMPT> "\numask 077\nPROMPT_COMMAND=\'printf "PUBLIC_USER_HOOK\\n" # preserve trailing comment\'\n')
        before = {p:hashlib.sha256(p.read_bytes()).hexdigest() for p in home.rglob('*') if p.is_file()}
        token = '1234567890ABCDEF1234567890ABCDEF'
        hook = tracker.replace('@ION_NONCE@',token)
        setup = 'eval "$(printf \'%s\' \'' + base64.b64encode(hook.encode()).decode() + "' | base64 -d)\""
        failure = "printf '\\033]1337;SetUserVar=IonCwd_"+token+"=ZGlzYWJsZWQ=\\007'"
        script = bootstrap.replace('@ION_HOOK@',setup).replace('@ION_FAILURE@',failure)
        child = pexpect.spawn('/bin/sh',['-c','sh -c '+shlex.quote(script)],cwd=work,
            env={**env,'HOME':str(home),'ZDOTDIR':str(home),'TMPDIR':str(cache),'HISTFILE':'/dev/null','TERM':'xterm-256color','LC_ALL':'en_US.UTF-8'},
            encoding='utf-8',timeout=15,preexec_fn=lambda: os.umask(0o027))
        def prompt():
            child.expect_exact('ION_AUTO_PROMPT> ')
            return child.before
        def report(path): return 'IonCwd_'+token+'='+base64.b64encode(('cwd:'+str(path)).encode()).decode()
        try:
            text = prompt()
            check(report(work) in text, shell+' initial cwd without setup input')
            check('PUBLIC_USER_HOOK' in text, shell+' user prompt hook preserved')
            dirs = list(cache.glob('ion-cwd.*'))
            check(len(dirs)==1 and (dirs[0].stat().st_mode & 0o777)==0o700, shell+' private temporary directory')
            child.sendline("mkdir -p '中文 space'; cd '中文 space'"); text = prompt()
            check(report(work/'中文 space') in text, shell+' Unicode cwd continuously reports')
            child.sendline("printf 'USER_%s\\n' \"$(umask)\""); text=prompt()
            check('USER_0077' in text or 'USER_077' in text, shell+' user umask retained')
            if zsh:
                child.sendline("printf 'ZDOT_%s\\n' \"$ZDOTDIR\""); text=prompt()
                check('ZDOT_'+str(custom) in text, shell+' custom ZDOTDIR retained')
            check(log.read_text().splitlines()==(['profile','rc','login'] if zsh else ['profile','rc']), shell+' user startup files executed in order')
            child.sendline('ion_cwd_off'); text=prompt()
            check('IonCwd_'+token+'=ZGlzYWJsZWQ=' in text, shell+' explicit disable still works')
            child.sendline('cd ..'); text=prompt()
            check('IonCwd_'+token not in text and 'PUBLIC_USER_HOOK' in text, shell+' disable preserves user hook')
            child.sendline('exit 23'); child.expect(pexpect.EOF); child.close()
            check(child.exitstatus==23, shell+' original shell exit status returned')
            check(not list(cache.glob('ion-cwd.*')) and sentinel.read_text()=='PUBLIC unrelated file', shell+' owned temporary files cleaned, unrelated file preserved')
            check(all(hashlib.sha256(p.read_bytes()).hexdigest()==digest for p,digest in before.items()), shell+' profile and rc bytes unchanged')
        finally:
            if child.isalive(): child.terminate(force=True)

for shell in sys.argv[1:]: run(shell)
print('PASS startup total',count)

# Unsupported shell stays on the ordinary path; no integration is attempted.
import subprocess
for shell in ['/bin/sh','/bin/bash','/nonexistent/zsh']:
    result=subprocess.run(['/bin/sh','-c',probe],env={**os.environ,'SHELL':shell},capture_output=True,timeout=10)
    check(result.returncode!=0 and not result.stdout.endswith(b'ION_CWD_SUPPORTED_V1'),shell+' unsupported capability rejected')

# A supported shell with unwritable/nonexistent temporary storage still opens a
# usable ordinary login shell and reports initialization failure explicitly.
with tempfile.TemporaryDirectory(prefix='ion-auto-fallback-') as temporary:
    root=pathlib.Path(temporary).resolve();home=root/'home';home.mkdir()
    (home/'.bash_profile').write_text('PS1="ION_FALLBACK> "\n')
    nonce='ABCDEF0123456789ABCDEF0123456789'
    failure="printf '\\033]1337;SetUserVar=IonCwd_"+nonce+"=ZGlzYWJsZWQ=\\007'"
    script=bootstrap.replace('@ION_HOOK@',':').replace('@ION_FAILURE@',failure)
    child=pexpect.spawn('/bin/sh',['-c','sh -c '+shlex.quote(script)],env={**os.environ,'HOME':str(home),'SHELL':'/opt/homebrew/bin/bash','TMPDIR':str(root/'missing'),'HISTFILE':'/dev/null'},encoding='utf-8',timeout=10)
    try:
        child.expect_exact('ION_FALLBACK> ')
        check('\x1b]1337;SetUserVar=IonCwd_'+nonce+'=ZGlzYWJsZWQ=\x07' in child.before,'failed temporary storage reports disabled and opens ordinary shell')
        child.sendline('exit 17');child.expect(pexpect.EOF);child.close()
        check(child.exitstatus==17,'fallback shell returns user exit status')
    finally:
        if child.isalive():child.terminate(force=True)
print('PASS startup final total',count)

# A user's read-only prompt setting is preserved; initialization becomes disabled
# rather than remaining indefinitely labelled as initializing.
with tempfile.TemporaryDirectory(prefix='ion-auto-readonly-') as temporary:
    root=pathlib.Path(temporary).resolve();home=root/'home';home.mkdir();cache=root/'tmp';cache.mkdir()
    profile=home/'.bash_profile';profile.write_text('PS1="ION_READONLY> "\nreadonly PROMPT_COMMAND=\'printf "PUBLIC_READONLY_HOOK\\n"\'\n')
    original=profile.read_bytes();nonce='ABCDEF0123456789ABCDEF0123456789'
    setup='eval "$(printf \'%s\' \''+base64.b64encode(tracker.replace('@ION_NONCE@',nonce).encode()).decode()+"' | base64 -d)\""
    failure="printf '\\033]1337;SetUserVar=IonCwd_"+nonce+"=ZGlzYWJsZWQ=\\007'"
    script=bootstrap.replace('@ION_HOOK@',setup).replace('@ION_FAILURE@',failure)
    child=pexpect.spawn('/bin/sh',['-c','sh -c '+shlex.quote(script)],env={**os.environ,'HOME':str(home),'SHELL':'/opt/homebrew/bin/bash','TMPDIR':str(cache),'HISTFILE':'/dev/null'},encoding='utf-8',timeout=10)
    try:
        child.expect_exact('ION_READONLY> ')
        check('IonCwd_'+nonce+'=ZGlzYWJsZWQ=' in child.before and 'PUBLIC_READONLY_HOOK' in child.before,'read-only prompt preserves user hook and explicitly disables integration')
        child.sendline('exit 0');child.expect(pexpect.EOF);child.close()
        check(profile.read_bytes()==original,'read-only prompt profile remains unchanged')
        check(not list(cache.glob('ion-cwd.*')),'read-only prompt temporary startup cleaned')
    finally:
        if child.isalive():child.terminate(force=True)
print('PASS startup verified total',count)
