# Production SSH Bridge Fixtures and Checks

The production helper and broker are `windows/Ion.SSHHelper` and
`windows/Ion.Platform/SSHBridge`. Their integration checks are in
`windows/Ion.Tests/SSHBridgeChecks.cs` and `SSHBridgeTerminalChecks.cs`, with
native UI acceptance modes in `windows/Ion.App`. The earlier standalone P0
helper implementation is retired and is not needed to build these checks.

## Loopback SSH/SFTP fixture

Use a Python environment containing [the pinned SSH fixture dependencies](../w3/requirements.txt):

```sh
python3 test/windows/ssh-bridge/fixture.py /path/to/new-fixture/root 22332
```

Choose an unused loopback port and a fresh parent directory. The parent receives
`fingerprint.txt` and `connections.jsonl`; the host private key is not saved.
An optional third argument delays SFTP reads/writes by 0–0.1 seconds, and an
optional fourth argument chooses `sh`, `bash` or `zsh`. Record the actual fixture
fingerprint and supply it to production checks; do not disable host-key verification.

The SFTP root is chrooted, but the real PTY shell runs as the invoking user and
is **not an OS sandbox**. Use only trusted fixed test commands. Credentials are
public synthetic test data, never real account credentials. The service binds
to loopback; any transport forwarding must be explicit, loopback-only and removed
when the owned test finishes. Do not expose this fixture as a general SSH server.

## Independent production-run evidence

- `verify-p1-fixture.py`: formal helper/broker protocol runs; use `--first`,
  `--runs` and `--interleaved` to select the intended connection sequence.
- `verify-p2-fixture.py`: sequential production UI and protocol-run evidence.
- `verify-p3-fixture.py`: production authentication/cancellation GUI and protocol evidence.
- `verify-p4-fixture.py`: production terminal and UI directory-follow evidence.

These scripts require the matching controlled run plan and selected server/UI
logs; they are not general parsers for arbitrary live sessions. Check each
script's `--help`. Historical stage labels identify the fixture contract, not
separate production implementations. Current app switches and data-directory
requirements are documented in [the Windows guide](../../../windows/README.md).

## Production directory-hook checks

The following run actual production resource scripts in local interactive PTYs,
using temporary HOME and TMPDIR directories:

```sh
python3 test/windows/ssh-bridge/check-directory-shell.py /path/to/bash-4.4 /path/to/current/bash /bin/zsh
python3 test/windows/ssh-bridge/auto_directory_shell_checks.py /path/to/bash-4.4 /path/to/current/bash /bin/zsh
```

Install [the shell-fixture dependencies](requirements-shell.txt) first. Checks
cover startup files, existing hooks, exit status, Unicode/quoted paths,
tmux/screen behavior and restoration of PROMPT_COMMAND state. They do not
replace a real production SSH connection, SFTP interaction or native UI run.
