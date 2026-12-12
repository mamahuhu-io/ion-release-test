# Localizing Ion: The Contributors' Guide

Ion uses platform-owned localization resources. The shared terminal core does
not select a UI language or translate terminal output and user-provided data.
GTK uses gettext; Apple, Windows and Android use their own resource systems.
See the [language policy](../docs/documentation-policy.md) before editing messages.

## GTK

In the GTK app runtime, translatable strings are mainly sourced from Blueprint
files (located under `src/apprt/gtk/ui`). Blueprints have a native syntax for
translatable strings, which look like this:

```zig
// Translators: This is the name of the button that opens the about dialog.
title: _("About Ion");
```

The `// Translators:` comment provides additional context to the translator
if the string itself is unclear as to what its purpose is or where it's located.

By default identical strings are collapsed together into one translatable entry.
To avoid this, assign a _context_ to the string:

```zig
label: C_("menu action", "Copy");
```

Translatable strings can also be sourced from Zig source files. This is useful
when the string must be chosen dynamically at runtime, or when it requires
additional formatting. The `i18n.` prefix is necessary as `_` is not allowed
as a bare identifier in Zig.

```zig
const i18n = @import("i18n.zig");

const text = if (awesome)
    i18n._("My awesome label :D")
else
    i18n._("My not-so-awesome label :(");

const label = gtk.Label.new(text);
```

If a string must be stored untranslated and only translated later, use
`i18n.N_` instead. This marks the string for extraction into the translation
template but returns the original msgid unchanged. A common use case is
compile-time or static metadata that is translated only when it is presented
to the user.

```zig
const i18n = @import("i18n.zig");

const Command = struct {
    title: [:0]const u8,
};

const cmd = Command{
    .title = i18n.N_("Reset Terminal"),
};

const label = gtk.Label.new(i18n._(cmd.title));
```

If `i18n._` is called at comptime, it returns the original msgid unchanged
while still marking the string for translation. For strings that are stored
untranslated and translated later, prefer `i18n.N_`.

All translatable strings are extracted into the _translation template file_,
located under `po/io.mamahuhu.ion.pot`. **This file must stay in sync with
the list of translatable strings present in source code or Blueprints at all times.**
Ion CI validates catalog syntax and product names. Check source/template
synchronization separately on a Linux host with the GTK extraction tools. You can update the translation template by running
`zig build update-translations`, which would also synchronize translation files
for other locales (`.po` files) to reflect the state of the template file.

During the build process, each locale in `.po` files is compiled
into binary `.mo` files, stored under `share/locale/<LOCALE>/LC_MESSAGES/io.mamahuhu.ion.mo`.
This can be directly accessed by `libintl`, which provide the various `gettext`
C functions that can be called either by Zig code directly, or by the GTK builder
(recommended).

> [!NOTE]
> For the vast majority of users, no additional library needs to be installed
> in order to get localizations, since `libintl` is a part of the GNU C standard
> library. For users using alternative C standard libraries like musl, they must
> use a stub implementation such as [`gettext-tiny`](https://github.com/sabotage-linux/gettext-tiny)
> that offer no-op symbols for the translation functions, or by using a build of
> `libintl` that works for them.

## macOS and iOS

Edit `macos/Sources/Localization/<locale>.lproj/Localizable.strings` and, for
localized application metadata, `InfoPlist.strings`. `L10n` in
`macos/Sources/Helpers/L10n.swift` selects native resources. Preserve existing
source keys and format placeholders; changing a key requires updating its callers
and every supported resource catalog together. Do not edit generated gettext
catalogs to change Apple application messages.

Run the source checks from the repository root:

```sh
python3 test/macos/apple-localization-checks.py
```

Native runtime tests live in `macos/Tests/AppleLocalizationRuntimeTests.swift`.
Check the actual macOS/iOS candidate for fallback, plural/format arguments,
long text, accessibility and saved language choices; source checks alone do not
establish UI acceptance.

## Windows

Edit `windows/Ion.Platform/Resources/Localization/<locale>.json`. The owning
`UILanguage` implementation handles keys, legacy bilingual messages, formatting
and English fallback. Preserve key identity and placeholder indices across all
catalogs. Existing bilingual callers are compatibility inputs, not permission to
add unlocalized diagnostics.

```sh
python3 windows/tools/localization_inventory.py --check-catalogs
```

The audit requires a .NET 10 SDK (see `windows/global.json`); set `ION_DOTNET`
when the executable is not on PATH. It parses C# with the SDK's Roslyn parser,
checks literal and interpolated resource keys against every catalog, and reports
unresolved resource selectors. CI rejects missing/empty keys, unequal catalogs,
placeholder mismatches and unresolved selectors. Do not suppress missing keys or
infer translations automatically from Apple resource matches.

Keep new messages in all supported catalogs. English fallback remains a runtime
safety measure for unknown keys; it is not a substitute for translations. Native
layout and translation quality still require UI review.

Run the portable settings/language checks in
[the Windows test guide](../test/windows/README.md), then verify the native app
selector, restart behavior and layout on Windows. Apple catalog matches shown
by the inventory are review candidates, not automatic translations.

## Android

Edit `android/localization/en.json` and `zh.json`; English values are the default
resources. Keep source keys, interpolation placeholders and translated values in
sync. `android/scripts/generate-localizations.py` generates Android XML resources
and Kotlin key mappings under `android/app/build/generated/localization/` during
the Gradle build. Do not edit generated files or bulk-rename Chinese source keys.

From the repository root, with the Android toolchain installed:

```sh
android/gradlew -p android :data:testDebugUnitTest :app:lintRelease :app:assembleQa
```

Check English fallback, system-language selection, non-Latin input, font scaling
and page navigation on an isolated QA installation. See
[Android development](../android/README.md) and
[Android validation](../docs/android-validation.md).
