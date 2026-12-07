# Security Policy

## Supported Versions

Security fixes are applied to the latest release and the default branch; older
releases may not receive backports.

## Reporting a Vulnerability

Please do not open a public issue for a security problem.

Report vulnerabilities privately through this repository's private
vulnerability reporting, or email [support@mamahuhu.io](mailto:support@mamahuhu.io)
with:

- the Ion version (`ion +version`) and platform,
- a description of the issue and its impact,
- reproduction steps or a proof of concept,
- any mitigations you are aware of.

Remove credentials, private keys, host names, and terminal contents from logs
and screenshots before sending them.

We aim to acknowledge reports within five business days and will coordinate a
fix and disclosure timeline with you. Please allow a reasonable period for a fix
before public disclosure.

## Scope

Ion is built on the Ghostty terminal core. Issues in behavior inherited from
upstream may also affect the Ghostty project and should be reported there when
they are not specific to Ion.

Ion-specific areas include configuration and data paths, the SSH host manager
and vault, SFTP and remote file services, WebDAV synchronization, settings,
localization, release tooling, and diagnostics.
