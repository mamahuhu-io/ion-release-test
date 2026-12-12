# Contributing to Ion

Ion is an independent project built on the Ghostty terminal core. Contributions
for Ion belong in the Ion repository, not the Ghostty issue tracker.

## Reports and proposals

By participating in this project, you agree to follow
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md). Security issues must be reported
privately as described in [SECURITY.md](SECURITY.md), not in a public issue.

Use the issue or discussion tools in the Ion repository where you obtained this
source. If those tools are unavailable, use the [Ion documentation and help
entry point](https://ion.mamahuhu.io/docs). Do not send Ion reports to the
upstream Ghostty tracker.

For a bug, include the Ion version (`ion +version`), operating system, steps to
reproduce, expected and actual behavior, and a minimal configuration. Remove
credentials, host names and private file content from logs before sharing them.
Discuss substantial changes with the maintainers before implementing them.

## Development and verification

See [HACKING.md](HACKING.md) for build commands and [AGENTS.md](AGENTS.md) for
agent guidance. Keep changes focused, document their behavior, and report the
checks you ran and any acceptance work that remains. Follow [AI_POLICY.md](AI_POLICY.md)
when using AI assistance.

## Naming and upstream boundaries

Use Ion for user-visible product text and new product features. Preserve
`libghostty`, `GhosttyKit`, `ghostty_*` APIs, terminal compatibility identifiers,
and upstream copyright and license notices. Do not rename core types just for
branding. See [product boundaries](docs/product-boundaries.md),
[retained identifiers](docs/upstream-identifiers.md), and
[upstream synchronization](docs/upstream-sync.md).

Changes to translations are described in [the localization guide](po/README_TRANSLATORS.md).
Contributions must preserve applicable licenses and third-party attribution.

## Language and documentation

Write documentation, explanatory code comments, API descriptions, test names and
maintainer-facing diagnostics in English. Put translated UI messages in the
localization system; retain multilingual input and Unicode test fixtures. Follow
the [documentation and language policy](docs/documentation-policy.md).
