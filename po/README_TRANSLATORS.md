# Localizing Ion: the translators' guide

Ion uses gettext for the GTK interface. The template is
`po/io.mamahuhu.ion.pot`; language catalogs are `po/<locale>.po`. The installed
translation domain is `io.mamahuhu.ion`. macOS uses its native app resources;
these catalogs cover GTK and associated translated resources.

Edit the appropriate `.po` file, preserving placeholders and format specifiers.
Use Ion for the product name in translated messages. Preserve upstream author
and translator credits and copyright headers. Preserve protocol and API names
such as `xterm-ghostty` and `libghostty` when they appear as technical identifiers.

To start a language catalog:

```sh
msginit -i po/io.mamahuhu.ion.pot -l <locale> -o po/<locale>.po
```

Keep the supported locale list in `src/build/GhosttyI18n.zig` in sync when adding
a language. Follow [CONTRIBUTING.md](../CONTRIBUTING.md) for the Ion contribution
process; upstream Ghostty localization teams do not manage Ion submissions.

On a Linux development host with gettext, GTK and Blueprint tools installed,
regenerate the source template and catalogs with:

```sh
zig build update-translations
bash .github/scripts/check-translations.sh
```

Before submitting, run `msgfmt --check --output-file=/dev/null po/<locale>.po`
and launch the GTK app in the target locale. Check labels, dialogs, wrapping,
accelerators and untranslated fallback text. Retain translated content when
updating a product name; do not replace translations with English.
