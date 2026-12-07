---
title: "Open source & acknowledgments"
description: "Acknowledging upstream work and preserving original licenses."
locale: "en"
route: "open-source"
section: "open-source"
order: 0
---

## Source code

Planned public source location (publication is a separate step): <a href="https://github.com/mamahuhu-io/Ion" target="_blank" rel="noopener noreferrer">mamahuhu-io/Ion</a>.

## Built on Ghostty

Ion builds on Ghostty and preserves the upstream terminal core and original MIT copyright notices. Ion's product work includes its identity, graphical settings, SSH workflows, release infrastructure, and privacy. Ion is an independent product, not an official Ghostty distribution.

## Main license

The root license preserves the following copyright:

> Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors
> Copyright (c) 2026 Mamahuhu and Ion contributors

[Read the complete MIT license](/licenses/ghostty-MIT.txt)

## Third-party notices recorded in the repository

| Component                                   | License text                                                                                             |
| ------------------------------------------- | -------------------------------------------------------------------------------------------------------- |
| Ghostty upstream code                       | [MIT](/licenses/ghostty-MIT.txt)                                                                         |
| Nerd Fonts assets and tools                 | [MIT and SIL Open Font License 1.1](/licenses/nerd-fonts.txt)                                            |
| AFL++ package helper                        | [MIT](/licenses/afl-MIT.txt)                                                                             |
| Embedded fonts                              | [OFL 1.1](/licenses/font-OFL.txt), [MIT](/licenses/font-MIT.txt), [BSD 2-Clause](/licenses/font-BSD.txt) |
| Sparkle, including nested component notices | [Complete license](/licenses/sparkle.txt)                                                                |
| iOS SSH and Swift dependencies              | [License and NOTICE bundle](/licenses/ios-ssh.txt)                                                       |
| Shared WebDAV XML (libxml2)                 | [Copyright and MIT license](/licenses/libxml2.txt)                                                       |
| Windows native SSH                          | [libssh2](/licenses/libssh2.txt), [OpenSSL](/licenses/openssl.txt)                                       |
| Windows theme collection                    | [Theme collection license](/licenses/themes.txt)                                                         |
| Optional SwiftHighlight engine              | [MIT](/licenses/swifthighlight.txt)                                                                      |

This list reflects the project's existing notices, not an exhaustive dependency inventory. Distributed artifacts must retain applicable third-party licenses. This page does not replace release-package license review.

This website is built with Astro. The application's open-source notices and the website's dependencies have different scopes.
