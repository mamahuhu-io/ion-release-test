#!/usr/bin/env python3
"""Shared notarytool submission with explicit Keychain, deadlines and private diagnostics."""
from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import uuid


def submit(artifact: Path, profile: str, *, keychain: str = '', timeout: int = 1800,
           log_directory: str = '') -> dict:
    if not profile or timeout < 1:
        raise ValueError('Notarization needs a credential profile and a positive timeout')
    credentials = ['--keychain-profile', profile]
    if keychain:
        credentials += ['--keychain', keychain]
    command = ['xcrun', 'notarytool', 'submit', str(artifact), *credentials,
               '--wait', '--timeout', f'{timeout}s', '--output-format', 'json']
    print(f'[notary] Submitting {artifact.name}; deadline {timeout}s')
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout + 120)
    except subprocess.TimeoutExpired:
        raise RuntimeError('notarytool exceeded its process deadline; the Apple submission may still be processing') from None
    try:
        response = json.loads(result.stdout)
    except (json.JSONDecodeError, TypeError):
        raise RuntimeError(f'notarytool failed without a JSON result (exit {result.returncode}); check authentication/network access') from None
    if not isinstance(response, dict):
        raise RuntimeError('notarytool returned an invalid result')
    directory = Path(log_directory) if log_directory else None
    if directory:
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        output = directory / (artifact.name + '.submission.json')
        output.write_text(json.dumps(response, indent=2) + '\n', encoding='utf-8')
        output.chmod(0o600)
    if result.returncode != 0 or response.get('status') != 'Accepted':
        request = response.get('id', '')
        try:
            request = str(uuid.UUID(request))
        except (ValueError, TypeError, AttributeError):
            request = ''
        if directory and request:
            log = directory / (artifact.name + '.notary-log.json')
            try:
                subprocess.run(['xcrun', 'notarytool', 'log', request, *credentials, str(log)],
                               capture_output=True, text=True, timeout=60, check=False)
                if log.exists():
                    log.chmod(0o600)
            except subprocess.TimeoutExpired:
                pass
        raise RuntimeError(f'Notarization was not accepted (status={response.get("status", "unknown")}, request={request or "unavailable"}); '
                           f'diagnostics: {directory or "set ION_NOTARY_LOG_DIR to retain results"}')
    print(f'[notary] Accepted {artifact.name}')
    return response


def submit_from_environment(artifact: Path, profile: str, keychain: str = '') -> dict:
    return submit(artifact, profile, keychain=keychain,
                  timeout=int(os.environ.get('ION_NOTARY_TIMEOUT_SECONDS', '1800')),
                  log_directory=os.environ.get('ION_NOTARY_LOG_DIR', ''))
