# Terminal theme catalog

`themes.json` is a generated, versioned snapshot of the same Ghostty theme package pinned in the repository root `build.zig.zon`:

- Source: https://deps.files.ghostty.org/ghostty-themes-release-20260216-151611-fc73ce3.tgz
- Zig package hash: `N-V-__8AABVbAwBwDRyZONfx553tvMW8_A2OKUoLzPUSRiLF`
- 463 themes; stable IDs are `ghostty:` plus the original filename.
- Every input currently has exactly 16 palette entries and six explicit RGB colors. The generator accepts only this complete subset and rejects unknown properties, duplicate entries, missing colors, or non-RGB syntax. It does not implement a second general Ghostty configuration parser.
- Each theme retains the original file SHA256. Literal values map directly to the colors returned by macOS `ThemePreview`; no platform color substitutions are made.
- Runtime code loads the catalog as an embedded resource. No user theme directory, network fetch, or arbitrary configuration execution is involved.

Generate or check from the cached package directory:

```sh
python3 windows/scripts/generate-themes.py /absolute/path/to/pinned/package
python3 windows/scripts/generate-themes.py /absolute/path/to/pinned/package --check
```

Retain `THEMES-LICENSE.txt` in Windows publish output. It is the upstream collection license from commit `fc73ce3` of https://github.com/mbadolato/iTerm2-Color-Schemes; individual theme rights remain with their authors as stated there. When updating the pinned package, review provenance, schema and license together before regenerating.
